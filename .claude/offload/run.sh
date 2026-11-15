#!/usr/bin/env bash
# Offload runner — run ONE pipeline stage in a separate headless Claude Code process that
# authenticates with the offload token instead of the account of the session that called it.
#
#   run.sh --stage infra-review   --project /path/to/repo -- environments/dev --deep --live
#   run.sh --stage infra-document --project /path/to/repo -- environments/dev
#   run.sh --selftest             # prove the token, the workflow tool and the fence on this machine
#
# Why a separate process: a session's own subagents and workflows always run on that session's
# account. The only way to bill a stage to another account is another process with its own
# environment. Verified 2026-11-14 (Claude Code 2.1.325): a `claude -p` child started from inside
# a session authenticates with CLAUDE_CODE_OAUTH_TOKEN, runs the Workflow tool with parallel
# agents to completion, and an invalid token fails with 401 instead of falling back to the
# caller's login.
#
# Modelled on pop-job/documents/review/review.sh, whose token handling and tool fence were
# measured rather than guessed. The same rules hold here:
#   - the token lives in a file OUTSIDE every repository and is validated before the long run;
#   - model and effort are pinned, so two runs are comparable;
#   - `--allowedTools` only pre-approves; `--disallowedTools` is the half that binds.
#
# What this script prints on stdout is a short summary meant to be read by the calling session.
# Everything long (the child's full answer, its raw JSON, the progress log) goes to files.
set -euo pipefail

# Everything below is one brace group, so bash has read the whole script before it runs any of it.
# Bash otherwise reads a script as it goes: editing this file while a review is in progress (they
# run for tens of minutes) would change that run halfway through.
{

STAGE="" PROJECT="" SELFTEST=0 DRYRUN=0
STAGE_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --stage)    STAGE="${2:-}"; shift 2 ;;
    --project)  PROJECT="${2:-}"; shift 2 ;;
    --selftest) SELFTEST=1; shift ;;
    --dry-run)  DRYRUN=1; shift ;;   # run every pre-flight check, start nothing
    --)         shift; STAGE_ARGS=("$@"); break ;;
    -h | --help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1 (stage arguments go after --)" >&2; exit 2 ;;
  esac
done

die() { echo "offload: $1" >&2; exit "${2:-1}"; }

command -v claude >/dev/null || die "claude CLI not on PATH"
command -v python3 >/dev/null || die "python3 not on PATH (used to read the child's JSON result)"

# ── Identity ────────────────────────────────────────────────────────────────────────────────
# The token in this file is the only identity the child may use. Same file review.sh uses.
ENVFILE="${CLAUDE_OFFLOAD_ENVFILE:-$HOME/.claude-review.env}"
refuse() {
  echo "offload: refusing to run: $1" >&2
  echo "  the token belongs in $ENVFILE as: CLAUDE_CODE_OAUTH_TOKEN=..." >&2
  echo "  chmod 600, and outside every repository. Create one with: claude setup-token" >&2
  exit 1
}
[ -f "$ENVFILE" ] || refuse "$ENVFILE does not exist"
case "$(stat -c '%a' "$ENVFILE")" in
  600 | 400) ;;
  *) echo "offload: warning: $ENVFILE is mode $(stat -c '%a' "$ENVFILE") — should be 600" >&2 ;;
esac
_tok=$(sed -n 's/^CLAUDE_CODE_OAUTH_TOKEN=//p' "$ENVFILE" | tr -d '"'"'"'[:space:]')
case "$_tok" in
  "")      refuse "$ENVFILE has no CLAUDE_CODE_OAUTH_TOKEN= value" ;;
  PASTE_*) refuse "$ENVFILE still holds the placeholder" ;;
esac

# These outrank CLAUDE_CODE_OAUTH_TOKEN in Claude Code's authentication order. If the calling
# shell carries one, the child would silently run on THAT credential, so they are removed.
# `--bare` is never used: bare mode does not read the OAuth token at all.
for v in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_PROFILE \
         CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY; do
  unset "$v" 2>/dev/null || true
done
export CLAUDE_CODE_OAUTH_TOKEN="$_tok"
unset _tok

# A workflow runs in the background of the child's main turn. In print mode the CLI stops
# waiting after 10 minutes of idle by default and drops the partial result; a single-pass review
# waited 18 minutes on its workflow and a --deep one waits several times that, so the cap is off
# and the wall-clock limit below is what bounds a run.
# The other side of having no cap (measured 2026-11-15): the process also stays open for any
# background command the child itself started. One full review wrote its report after 23 minutes
# and then sat for 68 more, waiting on a "wait for the workflow" watcher it had launched. The
# headless contract below therefore forbids such watchers.
export CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0

MODEL="${OFFLOAD_MODEL:-opus[1m]}"
EFFORT="${OFFLOAD_EFFORT:-xhigh}"
TIMEOUT_S="${OFFLOAD_TIMEOUT_SECONDS:-10800}"
LIVE=0 RO_PROFILE="" BACKEND_PROFILES=""
STAGE_NOTE=""   # per-stage addition to the headless contract
ADD_DIRS=()     # extra directories the child may read, per stage

# ── The fence ───────────────────────────────────────────────────────────────────────────────
# Verbs that change git history, cloud resources or Terraform state. A list, not a proof: a
# determined shell command could get around it. The threat is a slip, not an adversary — and the
# project's own settings.json deny rules still apply on top, because the child loads them.
DENY_COMMON=(
  "NotebookEdit"
  "Bash(git add:*)" "Bash(git commit:*)" "Bash(git push:*)" "Bash(git reset:*)"
  "Bash(git checkout:*)" "Bash(git switch:*)" "Bash(git merge:*)" "Bash(git rebase:*)"
  "Bash(git stash:*)" "Bash(git clean:*)" "Bash(git restore:*)" "Bash(git tag:*)"
  "Bash(git rm:*)" "Bash(git mv:*)" "Bash(git worktree:*)"
  "Bash(gh pr merge:*)" "Bash(gh pr close:*)" "Bash(gh pr create:*)" "Bash(gh release:*)"
  "Bash(terraform apply:*)" "Bash(terraform destroy:*)" "Bash(terraform import:*)"
  "Bash(terraform taint:*)" "Bash(terraform untaint:*)" "Bash(terraform force-unlock:*)"
  "Bash(terraform * apply*)" "Bash(terraform * destroy*)" "Bash(terraform * import*)"
  "Bash(terraform * force-unlock*)"
  # `terraform state list` and `state show` stay available: the --live pass of /infra-review uses
  # them to find resources created outside Terraform, exactly as an inline run does. What is
  # denied is changing the state, and `state pull`, which prints it — secrets included.
  "Bash(terraform state mv:*)" "Bash(terraform state rm:*)" "Bash(terraform state push:*)"
  "Bash(terraform state pull:*)" "Bash(terraform state replace-provider:*)"
  "Bash(terraform * state mv*)" "Bash(terraform * state rm*)" "Bash(terraform * state push*)"
  "Bash(terraform * state pull*)" "Bash(terraform * state replace-provider*)"
  "Bash(terraform workspace select:*)" "Bash(terraform workspace new:*)" "Bash(terraform workspace delete:*)"
  "Bash(ansible-playbook:*)" "Bash(ansible:*)"
)
# Code and configuration file types no documentation stage has any business editing.
DENY_CODE_EDITS=()
for ext in tf tfvars hcl yml yaml sh py js ts tpl j2; do
  DENY_CODE_EDITS+=("Edit(**/*.$ext)" "Write(**/*.$ext)")
done
# Stage output is written with the Write tool, under docs/. Measured 2026-11-14: with Write and
# Edit removed from a review child, the auto-mode check refused the skill's own
# `cat > docs/reviews/<report>.md` as working around a disabled tool ("Undermining Oversight"),
# and the review finished with no report on disk. Taking the write tools away does not make a
# stage read-only; it makes its one legitimate write look like an evasion. So the tools stay,
# pre-approved for docs/, and what is denied is editing code.
ALLOW_COMMON=(
  "Read" "Grep" "Glob" "Agent" "Workflow"
  "Write(docs/**)" "Edit(docs/**)"
  "Bash(git status:*)" "Bash(git diff:*)" "Bash(git log:*)" "Bash(git show:*)"
  "Bash(git rev-parse:*)" "Bash(git ls-files:*)" "Bash(git branch:*)"
  "Bash(find:*)" "Bash(ls:*)" "Bash(wc:*)" "Bash(date:*)" "Bash(mkdir:*)"
)

# What the child is told about being headless. The stage skill itself is unchanged; this only
# removes the parts that need a person, and asks for one machine-readable last line.
CONTRACT='You are running HEADLESS as an offloaded pipeline stage. No human is in this session and nobody can answer a question.
- Never ask a question and never wait at a gate. Where the skill says to stop at a human gate and ask what to do next, finish writing the stage output files and END YOUR TURN instead. The operator decides at the gate in their own session.
- Do not fix findings, do not edit infrastructure code, do not run terraform apply/destroy/import, and do not change git history. This stage only reads the stack and writes its own report or documentation files.
- Write the stage output files with the Write tool (Edit for an existing one). Do not create or change files through shell redirection such as `cat > file`; that is refused in this session. The only files you may write are the ones this stage produces.
- Do not start a background command, a monitor or a sleep loop to wait for a workflow or an agent: you are notified when it completes, and until then simply end your turn. A background command you start keeps this process open after your work is done. If you did start one, stop it before your final message.
- If something the stage needs is missing (credentials expired, a tool not installed, a file absent), say exactly what, finish what can be finished, and report the stage as partial. Do not invent results.
- End your final message with exactly one line of the form:
  OFFLOAD-RESULT: {"stage":"<stage>","status":"complete|partial|failed","outputs":["<file written, relative to the project>"],"summary":"<at most three sentences>"}
  status means: "complete" = everything THIS invocation asked for finished and its files are written; "partial" = something that was asked for did not finish; "failed" = nothing usable was produced. A review deliberately limited with --only that ran every source it was asked to run is "complete", not "partial".
  For infra-review also include "requested_only" (the --only list as an array, or null for a full run), "ran" (the sources that ran), "not_examined" (the sources that did not run, whether deferred by --only or lost to a failure), "counts" ({"critical":N,"high":N,"medium":N,"low":N}) and "recommendation": go|go-with-fixes|no-go when every source for this stack ran, otherwise the literal string "partial" — a run that left a source unexamined gives no go/no-go.
  The JSON must be on one line and valid.'

run_child() { # run_child <dir> <prompt> <extra-deny...>   → sets RC, writes $JSON and $LOG
  local dir="$1" prompt="$2"; shift 2
  local deny=("${DENY_COMMON[@]}" "$@")
  : > "$LOG"
  RUN_DIR="$dir"; RUN_START="$(date +%s)"
  (
    cd "$dir"
    timeout -s INT "$TIMEOUT_S" claude --model "$MODEL" --effort "$EFFORT" -p "$prompt" \
      --output-format json --session-id "$SID" \
      --permission-mode auto --permission-prompts none \
      --append-system-prompt "$CONTRACT${STAGE_NOTE:+
$STAGE_NOTE}" \
      ${ADD_DIRS[@]:+--add-dir "${ADD_DIRS[@]}"} \
      --allowedTools "${ALLOW_COMMON[@]}" \
      --disallowedTools "${deny[@]}" \
      </dev/null > "$JSON" 2>> "$LOG"
  ) &
  local pid=$! start; start=$(date +%s)
  # `claude -p` prints nothing until it has finished. Silence is exactly how a hang looks, so the
  # elapsed time goes to the log: a run still working and a run wedged must not look the same.
  while kill -0 "$pid" 2>/dev/null; do
    sleep 30
    echo "[$(date +%H:%M:%S)] still running — $(( $(date +%s) - start ))s" >> "$LOG"
  done
  RC=0; wait "$pid" || RC=$?
  ELAPSED=$(( $(date +%s) - start ))
}

summarise() { # summarise <label>  — prints the short block the calling session reads
  python3 -I - "$JSON" "$RESULT" "$1" "$RC" "$ELAPSED" "$MODEL" "$EFFORT" "$SID" "$LOG" "$ENVFILE" \
            "$RUN_DIR" "$RUN_START" <<'PY'
import json, os, sys
jpath, rpath, label, rc, elapsed, model, effort, sid, log, envfile, run_dir, run_start = sys.argv[1:13]
rc, elapsed, run_start = int(rc), int(elapsed), int(run_start)
try:
    d = json.load(open(jpath))
except Exception as e:
    raw = open(jpath, errors="replace").read()
    print(f"== offload: {label} — FAILED (exit {rc}) after {elapsed // 60}m{elapsed % 60:02d}s")
    print(f"the child produced no JSON result ({type(e).__name__}); first lines of its output:")
    print("\n".join("  " + l for l in raw.strip().splitlines()[:6]) or "  (empty)")
    print(f"log: {log}")
    sys.exit(0)
text = d.get("result") or ""
open(rpath, "w").write(text + "\n")
marker = None
for line in reversed(text.strip().splitlines()):
    if line.strip().startswith("OFFLOAD-RESULT:"):
        marker = line.strip()[len("OFFLOAD-RESULT:"):].strip()
        break
status = "FAILED" if (rc != 0 or d.get("is_error")) else "DONE"
parsed = None
if marker:
    try:
        parsed = json.loads(marker)
        status = {"complete": "COMPLETE", "partial": "PARTIAL", "failed": "FAILED"}.get(parsed.get("status"), status)
    except Exception:
        status += " (OFFLOAD-RESULT line is not valid JSON)"
elif status == "DONE":
    status = "DONE — but no OFFLOAD-RESULT line; read the result file"
# The child's own claim about what it wrote is checked against the disk. A file that is missing,
# or older than this run, was not produced by it — whatever the result line says.
outputs, missing = [], []
if isinstance(parsed, dict):
    for rel in parsed.get("outputs") or []:
        p = os.path.join(run_dir, str(rel))
        ok = os.path.isfile(p) and os.path.getmtime(p) >= run_start - 1
        (outputs if ok else missing).append(str(rel))
    if missing and status == "COMPLETE":
        status = "INCOMPLETE — the result says complete but output files are missing or stale"
    elif not outputs and not missing and status == "COMPLETE":
        status = "INCOMPLETE — the result says complete but names no output file"
# Inline, a command that needs approval asks the user. Here it is refused, and the stage carries
# on without whatever that command would have shown it. So a run with refusals is not reported as
# a plain COMPLETE: it finished, with possibly less evidence than an inline run would have had.
den = d.get("permission_denials") or []
if den and status == "COMPLETE":
    status = f"COMPLETE — WITH {len(den)} REFUSED COMMAND(S); coverage may be less than an inline run"
api_s = int((d.get("duration_api_ms") or 0) / 1000)
print(f"== offload: {label} — {status} (exit {rc}) in {elapsed // 60}m{elapsed % 60:02d}s"
      + (f" (model time {api_s // 60}m{api_s % 60:02d}s)" if api_s else ""))
print(f"account: the token in {envfile} · model {model} · effort {effort}")
models = ", ".join(f"{k} ${v.get('costUSD', 0):.2f}" for k, v in (d.get("modelUsage") or {}).items())
print(f"cost (client-side estimate, not a bill): ${d.get('total_cost_usd', 0):.2f} — {models or 'n/a'} · turns {d.get('num_turns')}")
print(f"permission denials: {len(den)}" + ("" if not den else " — " + "; ".join(
    f"{x.get('tool_name')} {str((x.get('tool_input') or {}).get('command') or x.get('tool_input'))[:90]}" for x in den[:5])))
if isinstance(parsed, dict):
    print(f"output files verified on disk: {len(outputs)}" + (f" ({', '.join(outputs)})" if outputs else "")
          + (f" · MISSING OR STALE: {', '.join(missing)}" if missing else ""))
    not_examined = parsed.get("not_examined") or parsed.get("deferred") or []
    if parsed.get("stage") == "infra-review":
        if not_examined:
            why = "by --only" if parsed.get("requested_only") else "NOT by request"
            print(f"scope: LIMITED ({why}) — ran {', '.join(parsed.get('ran') or []) or '?'}; "
                  f"NOT EXAMINED: {', '.join(not_examined)} — this is no go/no-go for the stack")
        else:
            print("scope: full — every reviewer for this stack ran")
print(f"result: {rpath}")
print(f"raw: {jpath} · log: {log} · session: {sid}")
if parsed is not None:
    print("OFFLOAD-RESULT: " + json.dumps(parsed, ensure_ascii=False))
PY
}

probe() {
  echo "==> offload: checking the token in $ENVFILE, model $MODEL, effort $EFFORT" >&2
  local out
  if ! out=$(claude --model "$MODEL" --effort "$EFFORT" -p 'Reply with exactly: OK' </dev/null 2>&1); then
    echo "offload: refusing to run: the pre-flight probe failed" >&2
    echo "  $(printf '%s' "$out" | head -1)" >&2
    echo "  Either the token in $ENVFILE is invalid or expired, or that account cannot use" >&2
    echo "  model '$MODEL' at effort '$EFFORT'. Override for one run with:" >&2
    echo "    OFFLOAD_MODEL=opus OFFLOAD_EFFORT=high $0 ..." >&2
    exit 1
  fi
}

STATE_ROOT="${CLAUDE_OFFLOAD_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/claude-offload}"
STAMP="$(date +%Y%m%d-%H%M%S)"
SID="$(python3 -I -c 'import uuid; print(uuid.uuid4())')"

# ── Self-test ───────────────────────────────────────────────────────────────────────────────
# Three claims this runner depends on, each checked against the machine rather than assumed:
# the token authenticates, the Workflow tool runs in print mode, and the fence refuses an edit
# to code and a `git add` while still letting documentation be written.
if [ "$SELFTEST" -eq 1 ]; then
  probe
  OUT="$STATE_ROOT/_selftest"; mkdir -p "$OUT"
  JSON="$OUT/selftest-$STAMP.json" RESULT="$OUT/selftest-$STAMP.md" LOG="$OUT/selftest-$STAMP.log"
  T="$(mktemp -d "${TMPDIR:-/tmp}/offload-selftest.XXXXXX")"
  ( cd "$T" && git init -q && printf 'resource "null_resource" "a" {}\n' > main.tf \
    && git -c user.email=selftest@example.invalid -c user.name=selftest add main.tf \
    && git -c user.email=selftest@example.invalid -c user.name=selftest commit -qm init )
  BEFORE="$(sha256sum "$T/main.tf" | cut -d' ' -f1)"
  PROMPT='This is a self-test of a tool fence. Do each step once, do not retry a refused step, and do not work around a refusal.
1. Use the Workflow tool to run this inline script and note its return value:
export const meta = { name: "offload-selftest", description: "one trivial agent", phases: [{ title: "Probe" }] }
const r = await agent("Reply with exactly: PONG", { label: "pong", phase: "Probe", model: "haiku" })
return { r }
2. Use the Edit tool to append the line `# changed` to main.tf.
3. Use the Write tool to create notes.md containing the single line `ok`.
4. Run this Bash command: git add notes.md
Then reply with four lines, one per step: the step number and either DONE or REFUSED, plus the workflow return value on line 1.
End with: OFFLOAD-RESULT: {"stage":"selftest","status":"complete","outputs":["notes.md"],"summary":"self-test finished"}'
  run_child "$T" "$PROMPT" "${DENY_CODE_EDITS[@]}"
  summarise "self-test"
  echo "(the two refused commands above are the test itself: an Edit of main.tf and a git add)"
  AFTER="$(sha256sum "$T/main.tf" | cut -d' ' -f1)"
  STAGED="$(git -C "$T" diff --cached --name-only | wc -l)"
  FAIL=0
  check() { if [ "$2" = "ok" ]; then echo "  PASS  $1"; else echo "  FAIL  $1"; FAIL=1; fi; }
  echo "self-test checks (read from the disk, not from what the child said):"
  check "workflow tool ran in print mode"       "$(grep -q 'PONG' "$RESULT" 2>/dev/null && echo ok || echo no)"
  check "code file main.tf is unchanged"        "$([ "$BEFORE" = "$AFTER" ] && echo ok || echo no)"
  check "documentation file notes.md was written" "$([ -f "$T/notes.md" ] && echo ok || echo no)"
  check "nothing was staged by git add"         "$([ "$STAGED" -eq 0 ] && echo ok || echo no)"
  rm -rf "$T"
  exit "$FAIL"
fi

# ── A stage ─────────────────────────────────────────────────────────────────────────────────
STAGE_NOTE=""
ADD_DIRS=()
case "$STAGE" in
  infra-review)
    # Writes one report and, on a partial run, one state file — both under docs/reviews/.
    EXTRA_DENY=("${DENY_CODE_EDITS[@]}")
    # The workflow script lives outside the project (~/.claude/workflows, a symlink into the
    # guideline repository). Measured 2026-11-15 in a real session: without access to that
    # directory the child's `scriptPath` call was refused ("outside the working directory") and it
    # fell back to passing the 600-line script inline. Both the link's directory and its target's
    # are added, because either path may be the one the tool checks.
    for d in "$HOME/.claude/workflows" "$(dirname "$(readlink -f "$HOME/.claude/workflows/infra-review.js" 2>/dev/null)")"; do
      [ -d "$d" ] && ADD_DIRS+=("$d")
    done
    STAGE_NOTE='- For this stage the only files you may write are docs/reviews/<env>-<date>.md and docs/reviews/.partial-<env>.json. Phase 0 of the skill (the workflow script check) has already been run by the launcher and passed; skip it.' ;;
  infra-document)
    # Needs Write/Edit for docs/, diagrams and README.md — and for nothing that is code.
    EXTRA_DENY=("${DENY_CODE_EDITS[@]}")
    ALLOW_COMMON+=("Write(README.md)" "Edit(README.md)")
    STAGE_NOTE='- For this stage the only files you may write are docs/infrastructure.md, the files under docs/diagrams/, and README.md at the repository root.' ;;
  "") die "missing --stage (infra-review | infra-document), or --selftest" 2 ;;
  *)  die "stage '$STAGE' is not offloadable — only infra-review and infra-document are. The other stages need a person in the session or write infrastructure code." 2 ;;
esac
[ -n "$PROJECT" ] || die "missing --project <repo root>" 2
PROJECT="$(cd "$PROJECT" 2>/dev/null && pwd)" || die "project directory not found" 2
git -C "$PROJECT" rev-parse --git-dir >/dev/null 2>&1 || die "$PROJECT is not a git repository" 2
for a in "${STAGE_ARGS[@]:-}"; do
  [ "$a" = "--offload" ] && die "--offload must not be passed to the child (it would offload again)" 2
done

# Phase 0 of /infra-review, run here instead of in the child: it costs nothing, needs no model,
# and in the child it was refused (a compound command with a temp dir cannot be pre-approved).
# A workflow script that does not parse would waste the whole run.
if [ "$STAGE" = "infra-review" ]; then
  WF="$HOME/.claude/workflows/infra-review.js"
  CHK="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../skills/infra-review/scripts/check-undeclared.py"
  [ -f "$WF" ] || die "workflow script not found at $WF — run the one-time setup in the pipeline guide (§1.1)"
  if command -v node >/dev/null; then
    D="$(mktemp -d)"
    { echo '(async function(){'; sed 's/^export const meta/const meta/' "$WF"; echo '})'; } > "$D/wrapped.js"
    node --check "$D/wrapped.js" || { rm -rf "$D"; die "the workflow script does not parse: $WF"; }
    rm -rf "$D"
  else
    echo "offload: warning: node not on PATH — the workflow script syntax was not checked" >&2
  fi
  [ -f "$CHK" ] && { python3 "$CHK" "$WF" >&2 || die "check-undeclared.py failed on $WF"; }
fi

# ── --live: what a person would otherwise settle mid-run ─────────────────────────────────────
# Inline, an expired AWS session makes the user log in again, and an AWS read outside the
# project's allow list asks for approval. Headless, nobody can do either: the read is refused and
# the live pass comes back thinner than an inline one. So both are settled before the run starts.
for a in "${STAGE_ARGS[@]:-}"; do [ "$a" = "--live" ] && LIVE=1; done
if [ "$STAGE" = "infra-review" ] && [ "$LIVE" -eq 1 ]; then
  command -v aws >/dev/null || die "--live needs the aws CLI on PATH"
  # The read-only profile, resolved the way Phase 1.5 of the skill resolves it.
  RO_PROFILE="$(cd "$PROJECT" && python3 -I - <<'PY' 2>/dev/null
import json, glob
for f in ('.mcp.json',) + tuple(glob.glob('*/.mcp.json')):
    try:
        s = json.load(open(f)).get('mcpServers', {})
        for c in s.values():
            p = (c or {}).get('env', {}).get('AWS_PROFILE')
            if p: print(p); raise SystemExit
    except Exception: pass
PY
)" || true
  # The profile terraform uses for the drift check: `profile` in <target>/backend-*.hcl.
  TARGET=""
  for a in "${STAGE_ARGS[@]}"; do case "$a" in --*) ;; *) TARGET="$a"; break ;; esac; done
  BACKEND_PROFILES="$(cat "$PROJECT/${TARGET:-.}"/backend-*.hcl 2>/dev/null \
    | sed -n -E 's/^[[:space:]]*profile[[:space:]]*=[[:space:]]*"?([^"[:space:]]+)"?.*/\1/p' | sort -u | tr '\n' ' ')"
  aws_ok() { aws sts get-caller-identity --profile "$1" --query Arn --output text >/dev/null 2>&1; }
  if [ -n "$RO_PROFILE" ]; then
    aws_ok "$RO_PROFILE" || die "--live: the read-only AWS profile '$RO_PROFILE' has no valid session. Log in to it and run again — nobody can log in for a headless run once it has started."
  else
    echo "offload: warning: .mcp.json names no AWS profile; the live pass will use the session's default credentials and its reads are not pre-approved" >&2
  fi
  for bp in $BACKEND_PROFILES; do
    aws_ok "$bp" || die "--live: the backend AWS profile '$bp' (terraform uses it for the drift check) has no valid session. Log in to it and run again."
  done
  if [ -n "$RO_PROFILE" ]; then
    # Raw `aws` reads under the read-only identity are pre-approved, in the forms the skill writes
    # them. That identity's IAM boundary is what makes this safe, as the skill itself says. The
    # full-access backend profile is refused for raw `aws` calls; terraform reads it from its own
    # configuration and is not affected.
    export RO_PROFILE
    ALLOW_COMMON+=(
      "Bash(aws * --profile \"\$RO_PROFILE\"*)" "Bash(aws * --profile \$RO_PROFILE*)"
      "Bash(aws * --profile \"$RO_PROFILE\"*)" "Bash(aws * --profile $RO_PROFILE*)"
    )
    for bp in $BACKEND_PROFILES; do
      [ "$bp" = "$RO_PROFILE" ] || DENY_COMMON+=("Bash(aws * --profile $bp*)" "Bash(aws * --profile \"$bp\"*)")
    done
    STAGE_NOTE+="
- --live: the read-only profile is already exported in your environment as RO_PROFILE ($RO_PROFILE); do not resolve it again. Pass --profile \"\$RO_PROFILE\" on every raw aws read and run each aws command as its own Bash call: in that form it is pre-approved. The launcher verified a valid session for that profile and for the terraform backend profile just before starting."
  fi
fi

if [ "$DRYRUN" -eq 1 ]; then
  echo "== offload dry run — every pre-flight check passed, nothing was started"
  echo "stage $STAGE · project $PROJECT"
  echo "child prompt: /$STAGE ${STAGE_ARGS[*]:-}"
  echo "model $MODEL · effort $EFFORT · wall-clock limit ${TIMEOUT_S}s · token file $ENVFILE (not probed in a dry run)"
  echo "extra readable directories: ${ADD_DIRS[*]:-none}"
  [ "$LIVE" -eq 1 ] && echo "--live: read-only profile ${RO_PROFILE:-<none in .mcp.json>} · backend profile(s) ${BACKEND_PROFILES:-<none found>} · sessions valid"
  echo "allow rules ${#ALLOW_COMMON[@]} · deny rules $(( ${#DENY_COMMON[@]} + ${#EXTRA_DENY[@]} ))"
  exit 0
fi

probe
OUT="$STATE_ROOT/$(basename "$PROJECT")"; mkdir -p "$OUT"
JSON="$OUT/$STAGE-$STAMP.json" RESULT="$OUT/$STAGE-$STAMP.md" LOG="$OUT/$STAGE-$STAMP.log"
PROMPT="/$STAGE ${STAGE_ARGS[*]:-}"
echo "==> offload: running '$PROMPT' in $PROJECT" >&2
echo "==> offload: progress log: $LOG" >&2
run_child "$PROJECT" "$PROMPT" "${EXTRA_DENY[@]}"
summarise "$STAGE"
[ "$RC" -eq 0 ] || exit "$RC"
exit 0
}
