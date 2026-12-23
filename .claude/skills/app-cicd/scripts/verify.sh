#!/usr/bin/env bash
# verify.sh — the deterministic gate /app-cicd runs before it stops at G3c.
#
# Runs, against the repo's .github/ and Dockerfile, the same checks App CI runs on every PR:
#   actionlint                      workflow syntax, expressions, shellcheck of every run: block
#   zizmor --min-severity medium    workflow security (injection, unpinned uses, leaked credentials);
#                                   --strict-collection: a file it cannot parse FAILS, never "no findings"
#   hadolint (threshold: error)     the Dockerfile App CI lints (its `dockerfile:`), else ./Dockerfile
# With --baseline it also runs CI's scanners ONCE over the current code and prints what they find, so
# the first CI run is not a surprise. Baseline results are information, never a FAIL:
#   betterleaks over the history    semgrep p/default (full scan)    syft SBOM → grype
#   docker build + trivy image (only with a Dockerfile)
# The baseline reads a throwaway clone of HEAD with the working tree's uncommitted changes committed on
# top, deletions and renames included (ignored files excluded) — what the pull request will contain, not
# what is on disk.
# --local is for a repo with no GitHub (/app-cicd --local): no workflow gates, and the same scanners
# become the gate — a blocking finding FAILS. It also warns when no pre-commit hook is active.
# Whether devDependencies count is read from app-ci.yml, else $SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES,
# else the repo's .syft.yaml (what --local writes). With none of them --local counts them, and says so.
# The vulnerability databases (about 6 GB) stay in ~/.cache/app-cicd-verify: the first run downloads
# them, later ones take seconds. Safe to delete at any time.
#
# A gate never skips because a tool is missing, and it runs the VERSION CI runs: the installed binary
# when it RUNS (`--version`, not `command -v` — a pyenv shim answers yes for the wrong interpreter)
# and is the pinned version, else the pinned container image, else a different local version with
# a note. Neither binary nor Docker → that gate FAILS with the cause.
#
# Exit: 0 every gate passed · 1 a gate found problems · 2 a gate could not run (cause printed)
#
# Usage: verify.sh [--repo <dir>] [--baseline | --local]
set -uo pipefail

repo="."; baseline=0; localrun=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ -n "${2:-}" ] || { echo "FAIL: --repo needs a directory (empty: not inside a git work tree?)"; exit 2; }
            repo="$2"; shift 2 ;;
    --baseline) baseline=1; shift ;;
    --local) baseline=1; localrun=1; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
root=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || { echo "FAIL: not a git work tree: $repo"; exit 2; }
cd "$root" || exit 2

# Same pins as the templates (knowledge/templates/app-cicd). Bump both together.
IMG_ACTIONLINT="rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667"
IMG_ZIZMOR="ghcr.io/zizmorcore/zizmor:1.33.1@sha256:ecd3ffe6158de1322e05a044ed43749bee12b1dccb7e1a7859bc6ac4b2a1c516"
IMG_HADOLINT="hadolint/hadolint:v2.15.1@sha256:32dac94127fd60b7b7e3fbfc65e1383b9b5e25c9bfd7b8536de7a539fe68a12d"
IMG_SEMGREP="semgrep/semgrep:1.186.0@sha256:6e1b04340e60e910fbb4ddbf3c857ab0918f064417ad5ac530014ccb3cf8c8f1"
IMG_BETTERLEAKS="ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3"   # secret-scan.yml
IMG_SYFT="anchore/syft:v1.54.0@sha256:0356562f495d432056237fbea5cbc2d4839c9c75cd500784a66de2e7cc95ca7c"
IMG_GRYPE="anchore/grype:v0.122.1@sha256:661583704a253c0448ed63998b5ea2cd9d5a76ee71eedc4aed439b8ce3e93a1c"
IMG_TRIVY="ghcr.io/aquasecurity/trivy:0.76.2@sha256:8f6bb947dbc528902e11f2f5be52f7b519f6a39d5d148f41166f2040499768fb"

have_docker=0; docker version >/dev/null 2>&1 && have_docker=1
pinned() { local v="${1#*:}"; v="${v%%@*}"; printf '%s' "${v#v}"; }   # image ref → bare version

# pick <tool> <image> — how a gate runs <tool>: "local" when the installed binary is the version CI
# pins, else "docker" (that exact image), else "local" with a note, else "none".
pick() {
  local tool="$1" want have
  want=$(pinned "$2")
  if have=$("$tool" --version 2>/dev/null); then
    if [[ "$have" == *"$want"* ]]; then echo local; return; fi
    if [ "$have_docker" = 1 ]; then echo docker; return; fi
    echo "note  $tool: installed $(head -1 <<<"$have" | tr -s ' ') is not CI's $want — results may differ" >&2
    echo local; return
  fi
  if [ "$have_docker" = 1 ]; then echo docker; else echo none; fi
}

# in_container <image> <args…> — the repo mounted read-only at /repo, run as the caller.
in_container() {
  local img="$1"; shift
  docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$root:/repo:ro" -w /repo "$img" "$@"
}

fails=0; unrunnable=0
report() {  # report <gate> <rc> — rc 0 pass; 99/125-127 could-not-run; anything else = findings
  case "$2" in
    0)  printf 'PASS  %s\n' "$1" ;;
    99) printf 'FAIL  %s — could not run (no working binary and no Docker)\n' "$1"; unrunnable=1 ;;
    # 125 = docker could not start the container (image pull refused, daemon error); 126/127 = the
    # binary is not executable / not found. The gate never ran — that is not "the code has problems".
    125|126|127) printf 'FAIL  %s — could not run (rc=%s: image pull or binary failure)\n' "$1" "$2"; unrunnable=1 ;;
    *)  printf 'FAIL  %s (rc=%s)\n' "$1" "$2"; fails=1 ;;
  esac
}

# tally <scanner> <rc> — a baseline line: 0 clean, 1 something blocks, 2 the scanner did not run.
# Information with --baseline; the verdict itself with --local.
tally() {
  [ "$localrun" = 1 ] || return 0
  case "$2" in 0) report "$1" 0 ;; 1) report "$1" 1 ;; *) report "$1" 127 ;; esac
}

if [ "$localrun" = 1 ]; then
  echo "SKIP  actionlint, zizmor — --local"
  wfn=$(find .github/workflows -maxdepth 1 \( -name '*.yml' -o -name '*.yaml' \) 2>/dev/null | wc -l | tr -d ' ')
  [ "$wfn" = 0 ] || echo "WARN  $wfn workflow file(s) in .github/workflows were NOT checked — remove them (git rm), or run without --local"
  # core.hooksPath lives in .git/config: a new clone has the hook file and no hook.
  hook="$(git rev-parse --git-path hooks)/pre-commit"
  kit_hook="$(dirname "$(readlink -f "$0")")/../../../../knowledge/templates/secret-scan/pre-commit"
  if [ ! -x "$hook" ]; then
    echo "WARN  no active pre-commit hook ($hook): commits are not scanned for secrets."
    echo "      Turn it on in this clone: chmod +x .githooks/pre-commit && git config core.hooksPath .githooks"
  elif [ -f "$kit_hook" ] && ! cmp -s "$hook" "$kit_hook"; then
    echo "note  $hook is not the kit's current pre-commit hook — compare it with $(readlink -f "$kit_hook")"
  fi
else
# --- gate 1: actionlint --------------------------------------------------------------------------
wfs=$(ls .github/workflows/*.yml .github/workflows/*.yaml 2>/dev/null)
if [ -z "$wfs" ]; then
  echo "FAIL  actionlint — no workflows under .github/workflows"; fails=1
else
  echo "== actionlint"
  # shellcheck disable=SC2086  # word-splitting the file list is intended
  case $(pick actionlint "$IMG_ACTIONLINT") in
    local)  actionlint -color=false $wfs; rc=$? ;;
    docker) in_container "$IMG_ACTIONLINT" -color=false $wfs; rc=$? ;;
    *)      rc=99 ;;
  esac
  report actionlint $rc
fi

# --- gate 2: zizmor (same threshold as CI; offline unless a token is available) -------------------
echo "== zizmor"
zargs=(--min-severity medium --strict-collection)
[ -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ] && zargs+=(--offline)
case $(pick zizmor "$IMG_ZIZMOR") in
  local)  zizmor "${zargs[@]}" .; rc=$? ;;
  docker) docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e GH_TOKEN -e GITHUB_TOKEN \
            -v "$root:/repo:ro" -w /repo "$IMG_ZIZMOR" "${zargs[@]}" .; rc=$? ;;
  *)      rc=99 ;;
esac
report zizmor $rc
case " ${zargs[*]} " in
  *" --offline "*) echo "note  zizmor ran OFFLINE; CI also runs its online audits (impostor commits, ref/version"
                   echo "      mismatch). To run those here too, set GH_TOKEN to a fine-grained token with NO"
                   echo "      repository or account permission (public read-only) — never one that can write." ;;
esac

# --- gate 2b: CI can install the zizmor verified above ---------------------------------------------
# The gate above runs the zizmor IMAGE. CI runs zizmor-action, which installs zizmor from lock files it
# ships — a zizmor newer than the pinned action has no lock, and every CI run dies "Unknown version"
# while this script says PASS. So check the pairing CI will actually use, and that it is this version.
echo "== zizmor-action pairing"
img_ver="${IMG_ZIZMOR#*:}"; img_ver="${img_ver%%@*}"
pairs=$(python3 -I - .github/workflows <<'PY'
import os, re, sys
d = sys.argv[1]
for f in sorted(os.listdir(d)):
    if not f.endswith((".yml", ".yaml")):
        continue
    lines = open(os.path.join(d, f), encoding="utf-8").read().splitlines()
    for i, line in enumerate(lines):
        m = re.search(r"uses:\s*zizmorcore/zizmor-action@(\S+)", line)
        if not m:
            continue
        col, version = line.index("uses:"), "unset"
        for nxt in lines[i + 1:]:
            s = nxt.strip()
            if s and not s.startswith("#") and len(nxt) - len(nxt.lstrip(" ")) < col:
                break
            v = re.match(r"version:\s*['\"]?([^'\"\s#]+)", s)
            if v:
                version = v.group(1)
        print(f, m.group(1), version)
PY
)
if [ -z "$pairs" ]; then
  echo "SKIP  zizmor-action pairing — no workflow uses zizmor-action"
else
  rc=0
  while read -r wf ref ver; do
    if [ "$ver" = unset ] || [ "$ver" = latest ]; then
      echo "      $wf: zizmor-action has no pinned version: (it would install whatever is newest)"; rc=1; continue
    fi
    if [ "${ver#v}" != "${img_ver#v}" ]; then
      echo "      $wf: CI runs zizmor $ver, this script ran $img_ver — bump IMG_ZIZMOR and the workflow together"; rc=1
    fi
    code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
             "https://raw.githubusercontent.com/zizmorcore/zizmor-action/$ref/support/locks/zizmor-${ver#v}.txt" 2>/dev/null)
    case "$code" in
      200) echo "      $wf: zizmor-action@${ref:0:12} ships the lock for zizmor $ver" ;;
      404) echo "      $wf: zizmor-action@${ref:0:12} has NO lock for zizmor $ver — CI fails every run; bump the action"; rc=1 ;;
      *)   echo "      $wf: could not reach GitHub to check the lock (HTTP ${code:-none})"; [ $rc = 0 ] && rc=99 ;;
    esac
  done <<<"$pairs"
  report "zizmor-action pairing" $rc
fi
fi   # --local

# --- gate 3: hadolint ------------------------------------------------------------------------------
# The Dockerfile CI lints is the one named in app-ci.yml's hadolint step — not necessarily ./Dockerfile.
ci_dockerfile=""
if [ -f .github/workflows/app-ci.yml ]; then
  ci_dockerfile=$(python3 -I - .github/workflows/app-ci.yml <<'PY'
import re, sys
t = open(sys.argv[1]).read()
m = re.search(r"hadolint/hadolint-action@[^\n]*\n(?:[ \t]+[^\s-][^\n]*\n)*?[ \t]+dockerfile:[ \t]*['\"]?([^\s'\"#]+)", t)
print(m.group(1) if m else ("Dockerfile" if "hadolint/hadolint-action@" in t else ""))
PY
)
fi
dockerfile="$ci_dockerfile"
[ -z "$dockerfile" ] && [ -f Dockerfile ] && dockerfile=Dockerfile
if [ -n "$dockerfile" ]; then
  echo "== hadolint ($dockerfile)"
  if [ ! -f "$dockerfile" ]; then
    echo "      App CI lints '$dockerfile', which does not exist — fix the container job's dockerfile:/context:"
    report hadolint 1
  else
    hargs=(--failure-threshold error)
    [ -f .hadolint.yaml ] && hargs+=(-c .hadolint.yaml)
    case $(pick hadolint "$IMG_HADOLINT") in
      local)  hadolint "${hargs[@]}" "$dockerfile"; rc=$? ;;
      docker) in_container "$IMG_HADOLINT" hadolint "${hargs[@]}" "$dockerfile"; rc=$? ;;
      *)      rc=99 ;;
    esac
    report hadolint $rc
  fi
else
  echo "SKIP  hadolint — no Dockerfile: App CI has no hadolint step and there is no ./Dockerfile"
fi

# --- baseline (information only) -------------------------------------------------------------------
if [ $baseline = 1 ]; then
  echo
  if [ "$localrun" = 1 ]; then echo "== scanners"; else echo "== baseline — what the first CI run will report (not a gate)"; fi
  if [ $have_docker = 0 ]; then
    if [ "$localrun" = 1 ]; then report scanners 99
    else echo "baseline: Docker is not running — cannot produce it here; the first CI run will."; fi
  else
    out=$(mktemp -d); img="app-cicd-baseline:$$"
    # Removes only what this run created: its own temp dir and its own image tag.
    trap 'rm -rf "$out"; docker image rm -f "$img" >/dev/null 2>&1' EXIT
    # What the pull request will contain: HEAD's history, plus the uncommitted changes (the workflows and
    # .grype.yaml this skill just wrote, say) as one commit that exists only in the clone. The clone's
    # files are emptied first, then filled from the real tree: a path that is gone — deleted, `git rm`,
    # the old name of a `git mv` — is then gone in the clone too.
    git clone -q --no-hardlinks "$root" "$out/src" 2>/dev/null
    (cd "$out/src" && git ls-files -z | xargs -0 -r rm -f -- 2>/dev/null)
    git ls-files -z --cached --others --exclude-standard | while IFS= read -r -d '' f; do
      if [ -L "$f" ] || [ -f "$f" ]; then     # a directory here is a submodule or a nested repo: not in a CI checkout
        mkdir -p "$out/src/$(dirname "$f")" && cp -pP "$f" "$out/src/$f"
      fi
    done
    # -f: an ignored file someone staged with `git add -f` will be committed, so it must be scanned.
    git -C "$out/src" add -A -f
    extra=$(git -C "$out/src" status --porcelain | wc -l | tr -d ' ')
    if [ "$extra" != 0 ]; then
      git -C "$out/src" -c user.name=baseline -c user.email=baseline@localhost -c commit.gpgsign=false \
        -c core.hooksPath=/dev/null commit -qm baseline
      echo "scanning HEAD + $extra uncommitted change(s)"
    fi
    # The modes a CI checkout has, whatever this machine's umask: a Dockerfile step that runs as a
    # non-root user must be able to read its files. $out itself stays 0700.
    chmod -R u=rwX,go=rX "$out/src"

    # Same arguments as secret-scan.yml. Rule, place and fingerprint only — never the value.
    blargs=(); [ -f "$out/src/.gitleaks.toml" ] && blargs=(--config /work/src/.gitleaks.toml)
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$out:/work" -w /work/src "$IMG_BETTERLEAKS" \
      git . --redact --no-banner "${blargs[@]}" --log-opts='--full-history --diff-merges=remerge HEAD' \
      --report-format json --report-path /work/betterleaks.json >/dev/null 2>"$out/betterleaks.err"
    # secret-scan.yml's second step: git shows no diff for a binary file, so the scanner never sees one.
    numstat() { git -C "$out/src" -c core.quotePath=false log --full-history "$@" HEAD --no-renames --diff-filter=d --numstat --format='commit %H'; }
    numstat --diff-merges=remerge > "$out/numstat" 2>/dev/null || {
      echo "note  git here is older than 2.35: binary files added by a merge commit are not checked (CI does)"
      numstat > "$out/numstat"
    }
    python3 -I - "$out/betterleaks.json" "$(git -C "$out/src" log -1 --format='%s %H' 2>/dev/null)" "$out/numstat" "$out/src/.gitleaksignore" <<'PY'
import json, os, re, sys
CRED = r'''(^|/)(\.vault_pass(\.txt)?|\.env(\.[^/]+)?|backend-[^/.]+\.hcl|\.mcp\.json|credentials\.json|id_(rsa|ed25519|ecdsa)|[^/]*\.(pem|key|p12|pfx)|[^/]*\.tfstate(\.backup)?|tfplan[^/]*|[^/]*\.tfplan[^/]*|(group|host)_vars/[^/]+/vault(\.ya?ml)?)$'''
TWIN = r'''(^|/)\.env\.example\.[^/]+$|\.(example|sample|template|dist)$'''
try:
    r = json.load(open(sys.argv[1])) or []
except Exception as e:
    print(f"secrets : could not run ({e})"); raise SystemExit(2)
subject, _, tip = sys.argv[2].rpartition(" ")
accepted = set(open(sys.argv[4], encoding="utf-8").read().splitlines()) if os.path.exists(sys.argv[4]) else set()
commit = ""
for line in open(sys.argv[3], encoding="utf-8", errors="replace"):
    line = line.rstrip("\n")
    if line.startswith("commit "):
        commit = line[7:]
    elif line.startswith("-\t-\t"):
        f = line[4:].strip('"')
        fp = f"{commit}:{f}:credential-file-committed:0"
        if re.search(CRED, f) and not re.search(TWIN, f) and fp not in accepted:
            r.append({"RuleID": "credential-file-committed", "File": f, "StartLine": 0, "Commit": commit, "Fingerprint": fp})
print(f"secrets : {len(r)} finding(s) in the history — {len(r)} would block (betterleaks)")
r.sort(key=lambda x: (x["File"], x["StartLine"], x["RuleID"], x.get("Commit", "")))   # so two runs can be compared
for x in r[:20]:
    new = subject == "baseline" and x.get("Commit") == tip
    print(f"          {x['RuleID']}  {x['File']}:{x['StartLine']}  "
          + ("(not committed yet)" if new else x["Fingerprint"]))
if len(r) > 20:
    print(f"          … and {len(r) - 20} more")
if r:
    print("          real → rotate it, then clean the history; false positive → its fingerprint in .gitleaksignore")
raise SystemExit(1 if r else 0)
PY
    tally secrets $?

    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$out/src:/src" -w /src "$IMG_SEMGREP" \
      semgrep scan --config p/default --metrics=off --json --quiet -o /src/.semgrep.json >/dev/null 2>&1
    python3 -I - "$out/src/.semgrep.json" <<'PY'
import json, sys, collections
try:
    r = json.load(open(sys.argv[1]))["results"]
except Exception as e:
    print(f"semgrep : could not run ({e})"); raise SystemExit(2)
c = collections.Counter(x["extra"].get("severity", "?").upper() for x in r)
blocking = sum(v for k, v in c.items() if k in ("ERROR", "HIGH", "CRITICAL"))
print(f"semgrep : {len(r)} finding(s) {dict(c)} — {blocking} would block a push-to-branch scan "
      "(PRs only block on NEW ones)")
rank = {"CRITICAL": 0, "ERROR": 1, "HIGH": 2, "WARNING": 3, "MEDIUM": 4}
r.sort(key=lambda x: (rank.get(x["extra"].get("severity", "?").upper(), 9), x["path"], x["start"]["line"], x["check_id"]))
for x in r[:20]:
    print(f"          {x['extra'].get('severity', '?').upper()}  {x['path']}:{x['start']['line']}  {x['check_id'].rsplit('.', 1)[-1]}")
if len(r) > 20:
    print(f"          … and {len(r) - 20} more")
raise SystemExit(1 if blocking else 0)
PY
    tally semgrep $?
    rm -f "$out/src/.semgrep.json"

    # Syft → SBOM → Grype as App CI does it, with App CI's devDependencies switch: Grype's own
    # directory scan ignores that switch and drops every dev-only package of a static client.
    devdeps=$(sed -nE "s/^[[:space:]]*SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES:[[:space:]]*['\"]?(true|false).*/\1/p" \
                .github/workflows/app-ci.yml 2>/dev/null | head -1)
    devdeps="${devdeps:-${SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES:-}}"
    sargs=()
    if [ -f "$out/src/.syft.yaml" ]; then
      sargs=(-c /src/.syft.yaml)
      [ -n "$devdeps" ] || devdeps=$(sed -nE 's/^[[:space:]]+include-dev-dependencies:[[:space:]]*(true|false).*/\1/p' "$out/src/.syft.yaml" | head -1)
    fi
    if [ -z "$devdeps" ]; then
      devdeps=false
      # The only gate there is must not pass because nobody said whether they count.
      if [ "$localrun" = 1 ] && git -C "$out/src" grep -q '"devDependencies"' -- package.json '*/package.json' 2>/dev/null; then
        devdeps=true
        echo "note  devDependencies: no choice recorded, so they count. Record it in .syft.yaml — javascript: include-dev-dependencies: true (static client) | false (server)"
      fi
    fi
    # Kept between runs; both tools refresh a stale database themselves. Not their default cache: one
    # left root-owned by an older `sudo`/container run fails the scan. The grype image has no writable
    # /tmp for a non-root user, so its temp files go here too.
    cache="${XDG_CACHE_HOME:-$HOME/.cache}/app-cicd-verify"; mkdir -p "$cache"
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e SYFT_CHECK_FOR_APP_UPDATE=false \
      -e SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES="$devdeps" -v "$out/src:/src:ro" "$IMG_SYFT" \
      dir:/src "${sargs[@]}" -o syft-json -q > "$out/sbom.json" 2>"$out/syft.err"
    gargs=(); [ -f "$out/src/.grype.yaml" ] && gargs=(--config /src/.grype.yaml)   # CI's accepted risks
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/cache -e TMPDIR=/cache -e GRYPE_DB_CACHE_DIR=/cache/db \
      -v "$cache:/cache" -v "$out/src:/src:ro" -v "$out/sbom.json:/sbom.json:ro" "$IMG_GRYPE" \
      sbom:/sbom.json "${gargs[@]}" --only-fixed --fail-on high -o json -q > "$out/grype.json" 2>"$out/grype.err"
    python3 -I - "$out/grype.json" "$out/sbom.json" "$devdeps" <<'PY'
import json, sys, collections
try:
    m = json.load(open(sys.argv[1]))["matches"]
    n = len(json.load(open(sys.argv[2]))["artifacts"])
except Exception as e:
    print(f"grype   : could not run ({e})"); raise SystemExit(2)
c = collections.Counter(x["vulnerability"]["severity"] for x in m)
block = c.get("High", 0) + c.get("Critical", 0)
print(f"grype   : {len(m)} fixable finding(s) {dict(c)} in {n} package(s), devDependencies "
      f"{'included' if sys.argv[3] == 'true' else 'excluded'} — {block} would block")
order = {"Critical": 0, "High": 1}
pk = {}
for x in m:
    sev = x["vulnerability"]["severity"]
    if sev not in order:
        continue
    a = x["artifact"]
    e = pk.setdefault((a["name"], a["version"]), {"sev": sev, "fix": set(), "ids": set(), "at": set()})
    e["sev"] = min(e["sev"], sev, key=order.get)
    e["fix"].update(x["vulnerability"].get("fix", {}).get("versions") or [])
    e["ids"].add(x["vulnerability"]["id"])
    e["at"].update(l["path"] for l in a.get("locations") or [])
rows = sorted(pk.items(), key=lambda kv: (order[kv[1]["sev"]], kv[0]))
for (name, ver), e in rows[:20]:
    print(f"          {e['sev'].upper()}  {name}@{ver} → {' | '.join(sorted(e['fix'])) or '?'}  "
          f"({len(e['ids'])} advisory(ies); {', '.join(sorted(e['at'])[:2])})")
if len(rows) > 20:
    print(f"          … and {len(rows) - 20} more package(s)")
raise SystemExit(1 if block else 0)
PY
    tally grype $?
    if [ -n "$dockerfile" ] && [ -f "$root/$dockerfile" ]; then
      if docker build -q -f "$out/src/$dockerfile" -t "$img" "$out/src" >/dev/null 2>"$out/build.err"; then
        # The pinned Trivy image scans a saved copy of the image — never the Docker socket, which
        # would hand the container the host's daemon.
        docker save -o "$out/image.tar" "$img"
        trivy_rc=0
        # No --severity: it would drop secrets as well, and most secret rules are MEDIUM or LOW. CI blocks
        # any secret, and HIGH/CRITICAL vulnerabilities with a fix; the count below does the same.
        if [ "$(pick trivy "$IMG_TRIVY")" = local ]; then
          TRIVY_CACHE_DIR="$cache/trivy" trivy image -q --scanners vuln,secret --ignore-unfixed \
            --format json -o "$out/trivy.json" --input "$out/image.tar" >/dev/null 2>"$out/trivy.err" || trivy_rc=$?
        else
          docker run --rm -u "$(id -u):$(id -g)" -e HOME=/cache -e TRIVY_CACHE_DIR=/cache/trivy \
            -v "$cache:/cache" -v "$out:/work" "$IMG_TRIVY" \
            image -q --scanners vuln,secret --ignore-unfixed \
            --format json -o /work/trivy.json --input /work/image.tar >/dev/null 2>"$out/trivy.err" || trivy_rc=$?
        fi
        [ "$trivy_rc" = 0 ] || echo "trivy   : exited $trivy_rc — $(tail -1 "$out/trivy.err" | cut -c1-300)"
        python3 -I - "$out/trivy.json" <<'PY'
import json, sys
try:
    res = json.load(open(sys.argv[1])).get("Results", [])
except Exception as e:
    print(f"trivy   : could not run ({e})"); raise SystemExit(2)
v = sum(x.get("Severity") in ("HIGH", "CRITICAL") for r in res for x in r.get("Vulnerabilities") or [])
s = sum(len(r.get("Secrets") or []) for r in res)
print(f"trivy   : {v} fixable HIGH/CRITICAL vulnerabilit(ies), {s} secret(s) in layers — {v + s} would block")
rows = {f"SECRET  {x.get('RuleID')}  {r.get('Target')}:{x.get('StartLine')}" for r in res for x in r.get("Secrets") or []}
rows = sorted(rows) + sorted({f"{x['Severity']}  {x['PkgName']}@{x['InstalledVersion']} → {x.get('FixedVersion', '?')}  ({x['VulnerabilityID']})"
                              for r in res for x in r.get("Vulnerabilities") or [] if x.get("Severity") in ("HIGH", "CRITICAL")})
for row in rows[:20]:
    print(f"          {row}")
if len(rows) > 20:
    print(f"          … and {len(rows) - 20} more")
raise SystemExit(1 if v + s else 0)
PY
        tally trivy $?
      else
        echo "build   : docker build FAILED — CI's container job will fail the same way:"
        tail -5 "$out/build.err"
        tally build 1
      fi
    fi
  fi
fi

echo
if [ $unrunnable = 1 ]; then echo "RESULT: FAIL — a gate could not run (see above)"; exit 2; fi
if [ $fails = 1 ]; then echo "RESULT: FAIL"; exit 1; fi
echo "RESULT: PASS"; exit 0
