# `/infra-document --offload` — run Stage 5 on the offload token

Read this file only when `$ARGUMENTS` contains `--offload`.

In this mode **this session does not write the document**. A separate headless Claude Code
process does, authenticated with the offload token. This session starts it, waits, and presents
Gate G5. Do not run Phases 1 to 4.5 of `SKILL.md` yourself.

## 1. Start the child

The child's arguments are `$ARGUMENTS` with `--offload` removed: the environment dir, unchanged.

```bash
SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/infra-document}")"
RUN="$(dirname "$(dirname "$SK")")/offload/run.sh"
[ -x "$RUN" ] || { echo "offload runner not found at $RUN"; exit 1; }
bash "$RUN" --stage infra-document --project "$(git rev-parse --show-toplevel)" -- <child arguments>
```

- Run it with the Bash tool and **`run_in_background: true`**.
- The child runs on `opus[1m]` at effort `xhigh`. If the user asks for another model or effort
  for this run, put `OFFLOAD_MODEL=<model> OFFLOAD_EFFORT=<level>` in front of `bash "$RUN"`.
- Before starting, note which of `docs/infrastructure.md`, `docs/diagrams/` and `README.md`
  already exist and their modification times, so you can tell afterwards what the child changed.
- Tell the user in two lines: what was started, and that you will be told when it ends. Then end
  your turn. Do not poll the log and do not sleep.

The child can create and edit documentation files. It cannot edit code or configuration file
types (`.tf`, `.tfvars`, `.hcl`, `.yml`, `.yaml`, `.sh`, `.py`, `.js`, `.ts`, `.tpl`, `.j2`),
stage or commit anything, or run a command that changes Terraform state or cloud resources: the
runner removes those from its session.

## 2. When it finishes

Read the runner's output: status, duration, cost estimate, permission denials, which output files
it verified on disk, where the child's full answer and log are (under
`~/.local/state/claude-offload/<project>/`, kept across days), and one `OFFLOAD-RESULT:` JSON line
listing the files it wrote.

The runner has already checked that each file under `outputs` exists and is newer than the run;
`INCOMPLETE` means one is missing or stale, and is a failure. Check one more thing yourself:
`git status --short` must show changes only in documentation files.

- **COMPLETE** — read the child's full answer at the `result:` path. It ends with the Gate G5
  summary block `SKILL.md` Phase 5 defines; show that block. Open each exported PNG yourself with
  the Read tool before presenting the gate: the child vision-checked its own render, and a second
  look from this session is cheap.
- **PARTIAL** — say exactly what is missing. The usual cause is that the drawio CLI could not
  export a PNG on this machine; `SKILL.md` Phase 4 describes the Mermaid fallback the child will
  have used.
- **FAILED** — show the runner's lines and the last lines of its log. Do **not** fall back to
  writing the document inline on this session's account without asking.

Always state the duration and the cost estimate, and name every permission denial.

## 3. Gate G5 — here, not in the child

Present the gate as `SKILL.md` "Phase 5: STOP at Gate G5" defines it and wait. Corrections the
user asks for are made in **this** session. Nothing is committed by either side.
