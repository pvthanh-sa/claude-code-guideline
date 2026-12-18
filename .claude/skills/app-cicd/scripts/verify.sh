#!/usr/bin/env bash
# verify.sh — the deterministic gate /app-cicd runs before it stops at G3c.
#
# Runs, against the repo's .github/ and Dockerfile, the same checks App CI runs on every PR:
#   actionlint                      workflow syntax, expressions, shellcheck of every run: block
#   zizmor --min-severity medium    workflow security (injection, unpinned uses, leaked credentials)
#   hadolint (threshold: error)     the Dockerfile App CI lints (its `dockerfile:`), else ./Dockerfile
# With --baseline it also runs the three scanners ONCE over the current code and prints what they
# find, so the first CI run is not a surprise. Baseline results are information, never a FAIL:
#   semgrep p/default (full scan)   grype over the lockfiles   docker build + trivy image
#
# A gate never skips because a tool is missing, and it runs the VERSION CI runs: the installed binary
# when it RUNS (`--version`, not `command -v` — a pyenv shim answers yes for the wrong interpreter)
# and is the pinned version, else the pinned container image, else a different local version with
# a note. Neither binary nor Docker → that gate FAILS with the cause.
#
# Exit: 0 every gate passed · 1 a gate found problems · 2 a gate could not run (cause printed)
#
# Usage: verify.sh [--repo <dir>] [--baseline]
set -uo pipefail

repo="."; baseline=0
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) repo="${2:?--repo needs a directory}"; shift 2 ;;
    --baseline) baseline=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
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
IMG_GRYPE="anchore/grype:v0.122.1@sha256:661583704a253c0448ed63998b5ea2cd9d5a76ee71eedc4aed439b8ce3e93a1c"
IMG_TRIVY="ghcr.io/aquasecurity/trivy:0.76.2@sha256:8f6bb947dbc528902e11f2f5be52f7b519f6a39d5d148f41166f2040499768fb"

have_docker=0; docker version >/dev/null 2>&1 && have_docker=1
runs() { "$@" >/dev/null 2>&1; }   # presence = the tool actually runs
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
zargs=(--min-severity medium)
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
                   echo "      mismatch). Set GH_TOKEN to a read-only token to run those here too." ;;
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
  echo "SKIP  hadolint — no container: App CI has no hadolint step and there is no ./Dockerfile (static client)"
fi

# --- baseline (information only) -------------------------------------------------------------------
if [ $baseline = 1 ]; then
  echo
  echo "== baseline — what the first CI run will report (not a gate)"
  if [ $have_docker = 0 ]; then
    echo "baseline: Docker is not running — cannot produce it here; the first CI run will."
  else
    out=$(mktemp -d)
    # Semgrep needs a writable checkout copy for its cache; scan a throwaway clone of HEAD so
    # uncommitted local files are not part of the answer.
    git clone -q --no-hardlinks "$root" "$out/src" 2>/dev/null
    chmod -R a+rwX "$out"
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "$out/src:/src" -w /src "$IMG_SEMGREP" \
      semgrep scan --config p/default --metrics=off --json --quiet -o /src/.semgrep.json >/dev/null 2>&1
    python3 -I - "$out/src/.semgrep.json" <<'PY'
import json, sys, collections
try:
    r = json.load(open(sys.argv[1]))["results"]
except Exception as e:
    print(f"semgrep : could not run ({e})"); raise SystemExit
c = collections.Counter(x["extra"].get("severity", "?").upper() for x in r)
blocking = sum(v for k, v in c.items() if k in ("ERROR", "HIGH", "CRITICAL"))
print(f"semgrep : {len(r)} finding(s) {dict(c)} — {blocking} would block a push-to-branch scan "
      "(PRs only block on NEW ones)")
PY
    # The grype image has no writable /tmp for a non-root user: give it a cache dir of its own.
    mkdir -p "$out/grype-cache" && chmod 777 "$out/grype-cache"
    gargs=(); [ -f "$out/src/.grype.yaml" ] && gargs=(--config /src/.grype.yaml)   # CI's accepted risks
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/cache -e TMPDIR=/cache -e GRYPE_DB_CACHE_DIR=/cache/db \
      -v "$out/grype-cache:/cache" -v "$out/src:/src:ro" "$IMG_GRYPE" \
      dir:/src "${gargs[@]}" --only-fixed --fail-on high -o json -q > "$out/grype.json" 2>"$out/grype.err"
    python3 -I - "$out/grype.json" <<'PY'
import json, sys, collections
try:
    m = json.load(open(sys.argv[1]))["matches"]
except Exception as e:
    print(f"grype   : could not run ({e}) — see the first CI run"); raise SystemExit
c = collections.Counter(x["vulnerability"]["severity"] for x in m)
block = c.get("High", 0) + c.get("Critical", 0)
print(f"grype   : {len(m)} fixable finding(s) {dict(c)} — {block} would block")
PY
    if [ -n "$dockerfile" ] && [ -f "$root/$dockerfile" ]; then
      if docker build -q -f "$out/src/$dockerfile" -t app-cicd-baseline:local "$out/src" >/dev/null 2>"$out/build.err"; then
        # The pinned Trivy image scans a saved copy of the image — never the Docker socket, which
        # would hand the container the host's daemon.
        docker save -o "$out/image.tar" app-cicd-baseline:local && chmod a+r "$out/image.tar"
        trivy_rc=0
        if [ "$(pick trivy "$IMG_TRIVY")" = local ]; then
          trivy image -q --scanners vuln,secret --severity HIGH,CRITICAL --ignore-unfixed \
            --format json -o "$out/trivy.json" --input "$out/image.tar" >/dev/null 2>&1 || trivy_rc=$?
        else
          docker run --rm -u "$(id -u):$(id -g)" -e HOME=/cache -e TRIVY_CACHE_DIR=/cache/trivy \
            -v "$out/grype-cache:/cache" -v "$out:/work" "$IMG_TRIVY" \
            image -q --scanners vuln,secret --severity HIGH,CRITICAL --ignore-unfixed \
            --format json -o /work/trivy.json --input /work/image.tar >/dev/null 2>&1 || trivy_rc=$?
        fi
        [ "$trivy_rc" = 0 ] || echo "trivy   : exited $trivy_rc"
        python3 -I - "$out/trivy.json" <<'PY'
import json, sys
try:
    res = json.load(open(sys.argv[1])).get("Results", [])
except Exception as e:
    print(f"trivy   : could not run ({e})"); raise SystemExit
v = sum(len(r.get("Vulnerabilities") or []) for r in res)
s = sum(len(r.get("Secrets") or []) for r in res)
print(f"trivy   : {v} fixable HIGH/CRITICAL vulnerabilit(ies), {s} secret(s) in layers — {v + s} would block")
PY
        docker image rm -f app-cicd-baseline:local >/dev/null 2>&1
      else
        echo "build   : docker build FAILED — CI's container job will fail the same way:"
        tail -5 "$out/build.err"
      fi
    fi
    rm -rf "$out"
  fi
fi

echo
if [ $unrunnable = 1 ]; then echo "RESULT: FAIL — a gate could not run (see above)"; exit 2; fi
if [ $fails = 1 ]; then echo "RESULT: FAIL"; exit 1; fi
echo "RESULT: PASS"; exit 0
