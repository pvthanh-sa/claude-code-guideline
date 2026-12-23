#!/usr/bin/env python3
"""tool-currency.py — evidence for the "is this tool still the right one?" check (/app-cicd Phase 1b).

For every action (`uses: owner/repo@<sha> # vX.Y.Z`) and every pinned tool image in the given
workflow files, report what a human needs before trusting it in a pipeline:

  pinned      the tag the pin claims (`# vX.Y.Z`) and whether the SHA really is that tag
  latest      the newest release, its date, and whether GitHub marks it immutable
  health      archived? days since the last release; a pin younger than the update cooldown
  advisories  published security advisories: the repo's own and, for an action, GitHub's database
  binaries    for an action that INSTALLS a tool (trivy-action, setup-trivy, zizmor-action,
              scan-action, sbom-action): the tool version it really installs — its version input,
              else the action's own default, which is flagged — checked like any other pin; and for
              zizmor-action, whether the pinned action ships the lock file for that version
              (without it every run fails)

It decides nothing. A flag means "read the release notes / advisory before keeping or bumping this",
not "bump". Newest is not automatically best: a major released last week can wait for its first
patch release. Exit 0; the flags are the output.

--fail-on-risk  exit 1 when a pin carries a RISK flag: affected by an advisory, SHA ≠ the tag its
                comment claims, a tag pin or a floating :latest, archived upstream, a tool the action
                cannot install, an unpinned tool version, or a lookup that failed (an unchecked pin is
                not a clean one). "newer:", the cooldown note and "no release in N days" are REVIEW
                flags: printed, never failing — a gate that is red until someone bumps a working pin
                gets ignored. For a scheduled job (the guideline repo's kit-currency.yml).

Needs `gh` with a usable token (`gh auth login`, or GH_TOKEN in Actions) for dates and advisories;
without it, falls back to `git ls-remote` and reports tags only — and --fail-on-risk fails.

Usage: tool-currency.py [--fail-on-risk] [workflow files or dirs ...]   (default: .github/workflows)
"""
import datetime as dt
import json
import os
import re
import subprocess
import sys

# Container images the kit runs, mapped to the repo that publishes them.
IMAGE_REPOS = {
    "semgrep/semgrep": "semgrep/semgrep",
    "rhysd/actionlint": "rhysd/actionlint",
    "ghcr.io/zizmorcore/zizmor": "zizmorcore/zizmor",
    "ghcr.io/betterleaks/betterleaks": "betterleaks/betterleaks",
    "hadolint/hadolint": "hadolint/hadolint",
    "anchore/grype": "anchore/grype",
    "anchore/syft": "anchore/syft",
    "ghcr.io/opengrep/opengrep": "opengrep/opengrep",
    "ghcr.io/aquasecurity/trivy": "aquasecurity/trivy",
}
USES = re.compile(r"uses:\s*([\w.-]+/[\w.-]+)(?:/[\w./-]+)?@([0-9a-f]{40}|[\w.-]+)\s*(?:#\s*(\S+))?")
# Actions that install a tool binary: action repo -> (tool repo, input that picks the version).
TOOL_ACTIONS = {
    "aquasecurity/trivy-action": ("aquasecurity/trivy", "version"),
    "aquasecurity/setup-trivy": ("aquasecurity/trivy", "version"),
    "zizmorcore/zizmor-action": ("zizmorcore/zizmor", "version"),
    "anchore/scan-action": ("anchore/grype", "grype-version"),
    "anchore/sbom-action": ("anchore/syft", "syft-version"),
}
COOLDOWN_DAYS = 7  # dependabot.yml `cooldown`: a release this young has not been out long enough
IMAGE = re.compile(r"((?:ghcr\.io/)?[\w.-]+/[\w.-]+):(v?\d[\w.-]*|latest)\b(?:@sha256:[0-9a-f]{64})?")
STALE_DAYS = 365
# Notes that make a pin a risk under --fail-on-risk; every other note is a review item.
RISK_MARKERS = ("AFFECTED by", "PIN≠TAG", "NOT SHA-PINNED", "FLOATING :latest", "ARCHIVED",
                "CANNOT INSTALL", "not found upstream", "SHA without a # tag comment",
                "version not pinned", "could not look up tag", "advisory lookup FAILED")


def run(cmd):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
        return r.returncode, r.stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return 1, ""


def gh_json(path):
    rc, out = run(["gh", "api", "-H", "Accept: application/vnd.github+json", path])
    if rc != 0 or not out:
        return None
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        return None


def tag_commit(repo, tag):
    """The commit a tag points at; "" when the tag does not exist; None when the lookup itself failed."""
    for _ in range(2):  # one retry: a transient network error must not read as "tag not found"
        rc, out = run(["git", "ls-remote", f"https://github.com/{repo}", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}"])
        if rc == 0:
            refs = {ref: sha for sha, ref in (line.split("\t") for line in out.splitlines())}
            return refs.get(f"refs/tags/{tag}^{{}}") or refs.get(f"refs/tags/{tag}") or ""
    return None


def latest_tag_from_git(repo):
    rc, out = run(["git", "ls-remote", "--tags", "--refs", f"https://github.com/{repo}"])
    tags = [l.split("refs/tags/")[1] for l in out.splitlines() if "refs/tags/" in l] if rc == 0 else []
    sem = [t for t in tags if re.fullmatch(r"v?\d+\.\d+\.\d+", t)]
    key = lambda t: tuple(int(x) for x in t.lstrip("v").split("."))
    return max(sem, key=key) if sem else None


def vtuple(v):
    nums = re.findall(r"\d+", v.split("-")[0])
    return tuple(int(n) for n in nums[:3]) + (0,) * (3 - len(nums[:3]))


CLAUSE = re.compile(r"(>=|<=|>|<|==?)?\s*(v?\d+(?:\.\d+)*(?:-[A-Za-z][\w.]*)?)")


def in_range(version, rng):
    """Whether `version` is inside an advisory's range; None when the range cannot be read. Maintainers
    type it by hand: '>= 4.0.0, < 6.0.0', '>= v0.69.0 && < v0.70.0', '>= 3.1 and < 3.4, or < 2'."""
    ops = {">=": lambda a, b: a >= b, "<=": lambda a, b: a <= b, ">": lambda a, b: a > b,
           "<": lambda a, b: a < b, "=": lambda a, b: a == b, "==": lambda a, b: a == b}
    inside = False
    for alternative in re.split(r"\|\||\bor\b", rng):
        clauses = CLAUSE.findall(alternative)
        if not clauses or re.sub(r"\band\b|[\s,&]", "", CLAUSE.sub("", alternative)):
            return None  # words, or a '1.0 - 2.0' span: for a person to read
        inside |= all(ops[op or "="](vtuple(version), vtuple(ver)) for op, ver in clauses)
    return inside


def affecting(advisories, repo, version):
    """(hits, unclear) — GHSA ids whose vulnerable range contains `version`, and ids that name this
    repo but give no range this script can test (those must be read, never assumed safe)."""
    names = {repo.lower(), repo.split("/")[1].lower(), f"github.com/{repo}".lower()}
    hits, unclear = set(), set()
    for a in advisories or []:
        for v in a.get("vulnerabilities") or []:
            name = ((v.get("package") or {}).get("name") or repo).lower()
            # Go modules are named github.com/<owner>/<repo>[/vN][/sub/pkg]
            if name not in names and not name.startswith(f"github.com/{repo.lower()}/"):
                continue
            rng = (v.get("vulnerable_version_range") or "").strip()
            inside = in_range(version, rng)
            if inside is None:
                unclear.add(a.get("ghsa_id", "?"))
            elif inside:
                hits.add(a.get("ghsa_id", "?"))
    return sorted(hits), sorted(unclear - hits)


def step_inputs(lines, i):
    """The `with:` inputs of the step whose `uses:` is lines[i] — scalar values only, which is all
    `version:` needs. The step's keys sit at the column of `uses:`; the step ends at the first line
    indented less than that (the next `- ` item, or the end of the job)."""
    key_col = lines[i].index("uses:")
    inputs, in_with, with_col = {}, False, None
    for line in lines[i + 1:]:
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        col = len(line) - len(line.lstrip(" "))
        if col < key_col:
            break
        if col == key_col:
            in_with = stripped.startswith("with:")
            with_col = None
            continue
        if in_with:
            with_col = with_col or col
            m = re.match(r"([\w-]+):\s*(.*?)\s*(?:#.*)?$", stripped)
            if col == with_col and m and m.group(2):
                inputs[m.group(1)] = m.group(2).strip("'\"")
    return inputs


def action_default(repo, ref, name):
    """Default of input `name` in the action's metadata at `ref` (None when it cannot be read)."""
    for fn in ("action.yml", "action.yaml"):
        rc, out = run(["gh", "api", "-H", "Accept: application/vnd.github.raw", f"repos/{repo}/contents/{fn}?ref={ref}"])
        if rc == 0 and out:
            m = re.search(rf"^  {re.escape(name)}:\n(?:(?:    .*)?\n)*?    default:\s*['\"]?([^'\"\n]+)", out + "\n", re.M)
            return m.group(1).strip() if m else None
    return None


def collect(paths, have_gh=False):
    files = []
    for p in paths:
        if os.path.isdir(p):
            files += [os.path.join(p, f) for f in sorted(os.listdir(p))
                      if f.endswith((".yml", ".yaml")) or f in ("pre-commit", "pre-push")]   # git hooks pin images too
        elif os.path.isfile(p):
            files.append(p)
    found, extra = {}, {}   # extra: (kind, repo) -> set of notes that belong to that row
    for f in files:
        lines = open(f, encoding="utf-8").read().splitlines()
        for i, line in enumerate(lines):
            m = USES.search(line)
            if m and not m.group(1).startswith("."):
                repo, ref, comment = m.groups()
                if not re.fullmatch(r"[0-9a-f]{40}", ref):
                    comment = ref  # a tag pin claims itself
                found.setdefault(("action", repo), set()).add((ref, comment or ""))
                if repo in TOOL_ACTIONS:
                    tool, key = TOOL_ACTIONS[repo]
                    inputs = step_inputs(lines, i)
                    if inputs.get("skip-setup-trivy", "false") == "true":
                        continue  # reuses a binary an earlier step installed
                    version = inputs.get(key)
                    if not version or version == "latest":
                        default = action_default(repo, ref, key) if have_gh else None
                        if not default and not version:   # the default lives in the action's code
                            extra.setdefault(("action", repo), set()).add(
                                f"{tool} version not pinned in {os.path.basename(f)} — the action picks its own; set {key}")
                            continue
                        version = default or version or "latest"
                        extra.setdefault(("action", repo), set()).add(
                            f"{tool} version not pinned in {os.path.basename(f)} — the action installs {version}")
                    found.setdefault(("tool", tool), set()).add((version, version))
                    if repo == "zizmorcore/zizmor-action" and re.fullmatch(r"\d[\w.-]*", version) and have_gh:
                        lock = f"repos/{repo}/contents/support/locks/zizmor-{version.lstrip('v')}.txt?ref={ref}"
                        if run(["gh", "api", lock])[0] != 0:
                            extra.setdefault(("action", repo), set()).add(
                                f"CANNOT INSTALL zizmor {version}: no lock file at this pin — every run fails; "
                                "bump the action (or set the version it ships)")
                continue
            for im in IMAGE.finditer(line):
                name, tag = im.groups()
                if name in IMAGE_REPOS:
                    found.setdefault(("image", IMAGE_REPOS[name]), set()).add((tag, tag))
    return found, extra


def main():
    args = sys.argv[1:]
    fail_on_risk = "--fail-on-risk" in args
    paths = [a for a in args if a != "--fail-on-risk"] or [".github/workflows"]
    # A real API call, not `gh auth status`: an Actions GITHUB_TOKEN can read the API while
    # `gh auth status` still reports it as not logged in.
    have_gh = run(["gh", "api", "rate_limit", "--jq", ".rate.remaining"])[0] == 0
    found, extra = collect(paths, have_gh)
    if not found:
        print("no pinned actions or known tool images found in", " ".join(paths))
        return 0
    if not have_gh:
        print("note: gh is not authenticated — release dates and advisories unavailable, tags only\n")
        if fail_on_risk:
            print("RISK: --fail-on-risk needs gh — without advisories no pin can be called clean")
            return 1
    now = dt.datetime.now(dt.timezone.utc)
    rows, flags, risks = [], 0, []
    for (kind, repo), pins in sorted(found.items()):
        info = gh_json(f"repos/{repo}") if have_gh else None
        rel = gh_json(f"repos/{repo}/releases/latest") if have_gh else None
        # Some repos publish other things as releases (github/codeql-action ships "codeql-bundle-*"):
        # only a vX.Y.Z release counts; otherwise fall back to the newest semver tag, undated.
        if rel and not re.fullmatch(r"v?\d+\.\d+\.\d+", rel.get("tag_name", "")):
            rel = None
        latest = rel.get("tag_name") if rel else latest_tag_from_git(repo)
        published = rel.get("published_at", "") if rel else ""
        age = (now - dt.datetime.fromisoformat(published.replace("Z", "+00:00"))).days if published else None
        immutable = rel.get("immutable") if rel else None
        # The repo's own advisories, and for an action GitHub's database too: the database holds
        # advisories written by others, and gets the repo's own days or weeks after they are published.
        adv = None
        if have_gh:
            sources = [gh_json(f"repos/{repo}/security-advisories?state=published&per_page=100")]
            if kind == "action":
                sources.append(gh_json(f"/advisories?ecosystem=actions&affects={repo}&per_page=100"))
            if all(isinstance(s, list) for s in sources):
                adv = [a for s in sources for a in s]
        for ref, claimed in sorted(pins):
            notes = []
            if kind == "action" and re.fullmatch(r"[0-9a-f]{40}", ref):
                real = tag_commit(repo, claimed) if claimed else None
                if not claimed:
                    notes.append("SHA without a # tag comment")
                elif real is None:
                    notes.append(f"could not look up tag {claimed} (network) — rerun")
                elif real == "":
                    notes.append(f"tag {claimed} not found upstream")
                elif real != ref:
                    notes.append(f"PIN≠TAG: {claimed} is {real[:12]}, pin is {ref[:12]}")
            elif kind == "action":
                notes.append("NOT SHA-PINNED")
            if claimed == "latest":
                notes.append("FLOATING :latest — pin a release (and a digest in CI)")
            elif latest and claimed and claimed.lstrip("v") != latest.lstrip("v"):
                notes.append(f"newer: {latest}")
            if latest and claimed and claimed.lstrip("v") == latest.lstrip("v") and age is not None \
                    and age < COOLDOWN_DAYS:
                notes.append(f"released {age} day(s) ago — inside the {COOLDOWN_DAYS}-day cooldown; wait unless it fixes something you need")
            notes += sorted(extra.get((kind, repo), ()))
            if info and info.get("archived"):
                notes.append("ARCHIVED")
            if age is not None and age > STALE_DAYS:
                notes.append(f"no release in {age} days")
            advisory_note = ""
            known = bool(claimed) and claimed != "latest"
            if have_gh and adv is None:
                notes.append("advisory lookup FAILED — rerun; absence of a flag proves nothing")
            elif adv and not known:
                notes.append(f"{len(adv)} advisory(ies) and no known version for this pin — read them")
            elif adv:
                hits, unclear = affecting(adv, repo, claimed)
                if hits:
                    notes.append(f"AFFECTED by {', '.join(hits)} — bump past the fixed version")
                if unclear:
                    notes.append(f"{', '.join(unclear)} give no readable version range — read them")
                if not hits and not unclear:
                    advisory_note = f" ({len({a.get('ghsa_id') for a in adv})} past advisory(ies), none affect this version)"
            flags += bool(notes)
            risky = [n for n in notes if any(m in n for m in RISK_MARKERS)]
            if risky:
                risks.append(f"{repo}@{claimed or ref[:12]}: {'; '.join(risky)}")
            rows.append((kind, repo, claimed or ref[:12], f"{latest or '?'} {published[:10]}".strip(),
                         "yes" if immutable else ("no" if immutable is False else "?"),
                         ("; ".join(notes) or "ok") + advisory_note))
    w = [max(len(str(r[i])) for r in rows + [("KIND", "REPO", "PINNED", "LATEST", "IMMUTABLE", "")]) for i in range(5)]
    hdr = ("KIND", "REPO", "PINNED", "LATEST (date)", "IMMUTABLE", "REVIEW")
    print("  ".join(h.ljust(w[i]) if i < 5 else h for i, h in enumerate(hdr)))
    for r in rows:
        print("  ".join(str(c).ljust(w[i]) if i < 5 else str(c) for i, c in enumerate(r)))
    print(f"\n{flags} of {len(rows)} pin(s) need a look. A flag is a reason to read release notes or an "
          "advisory, not an instruction to bump.")
    if fail_on_risk:
        for r in risks:
            print(f"RISK: {r}")
        print(f"{len(risks)} pin(s) at risk." if risks else "No pin at risk.")
        return 1 if risks else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
