# `/infra-review --offload` — run Stage 4 on the offload token

Read this file only when `$ARGUMENTS` contains `--offload`.

In this mode **this session does not run the review**. A separate headless Claude Code process
does, authenticated with the offload token, so the ~700k tokens of a full review are not spent on
this session's account. This session starts it, waits, and presents Gate G4. Do not run Phase 0,
1, 1.5 or 2 of `SKILL.md` yourself.

## 1. Start the child

The child's arguments are `$ARGUMENTS` with `--offload` removed and everything else unchanged and
in the same order: the target dir, `--deep`, `--live`, `--only …`, `--baseline …` / `--no-baseline`,
`--note "…"`.

```bash
SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/infra-review}")"
RUN="$(dirname "$(dirname "$SK")")/offload/run.sh"
[ -x "$RUN" ] || { echo "offload runner not found at $RUN"; exit 1; }
bash "$RUN" --stage infra-review --project "$(git rev-parse --show-toplevel)" -- <child arguments>
```

- Run it with the Bash tool and **`run_in_background: true`**. A review runs for tens of minutes,
  longer than a foreground command may.
- The child's main loop runs on `opus[1m]` at effort `xhigh`; the reviewer agents keep the models
  their definitions name. If the user asks for another model or effort for this run, put
  `OFFLOAD_MODEL=<model> OFFLOAD_EFFORT=<level>` in front of `bash "$RUN"`.
- With `--live`, the runner checks before starting that both AWS profiles have a valid session —
  the read-only one from `.mcp.json` and the backend one terraform uses for the drift check — and
  refuses to start, naming the profile, when one has expired. Nobody can log in for a headless
  run once it is under way, so relay that message and let the user log in and run again.
- Tell the user in two lines: what was started, and that you will be told when it ends. Then end
  your turn. Do not poll the log and do not sleep; the harness notifies you when the command exits.

The runner refuses to start when the token file is missing or the token is invalid, and says why.
Relay that message as it is.

## 2. When it finishes

Read the runner's output, about a dozen lines: status, duration, cost estimate, permission
denials, the output files it verified on disk, a `scope:` line, where the child's full answer and
log are (under `~/.local/state/claude-offload/<project>/`, kept across days), and one
`OFFLOAD-RESULT:` JSON line.

The runner has already checked the disk rather than the child's word. Go by its status and its
`scope:` line:

| Runner says | What it means | What you do |
|---|---|---|
| `COMPLETE`, `scope: full` | Every reviewer for this stack ran; the report is on disk. | Show the report header, then Gate G4. |
| `COMPLETE — WITH n REFUSED COMMAND(S)` | The run finished, but n commands that an inline run would have asked the user to approve were refused, so it may have seen less. | Name each refused command. Say whether it matters: a refused read in the live pass or inside a reviewer means reduced coverage. Then proceed as for the matching row above, and offer to run again once the command is allowed. |
| `COMPLETE`, `scope: LIMITED (by --only)` | The run did what was asked, and `--only` left some reviewers out on purpose. This is the expected result of `--only`, not a failure. | Show the report header; say plainly which sources were **not examined** and that this is no go/no-go for the stack; then Gate G4 for what was reviewed; then offer the follow-up run for the rest. |
| `PARTIAL`, or `scope: LIMITED (NOT by request)` | Something that was asked for did not finish. The child kept `docs/reviews/.partial-<env>.json`. | Say which sources ran and which did not. Offer to run the same command with `--offload` again: it resumes from the partial file. Present G4 only if the user wants to act on what is there. |
| `INCOMPLETE` | The child claimed success but its report is missing or older than the run. | Treat as a failure. Show the runner's lines. |
| `FAILED` | Nothing usable. | Show the runner's lines and the last lines of its log. |

On a failure, do **not** fall back to running the review inline on this session's account without
asking: the user passed `--offload` to avoid exactly that spend.

**The report header** is everything from the top of `docs/reviews/<env>-<date>.md` down to, but
not including, the first of `### Resolved since last review`, `### Accepted risks` or
`### Out of scope`. Show that part as written — it carries the recommendation, the severity
line, the change-since-last-review line, "Must fix before apply" and the live-stack block — and
give the path for the rest. Do not paste the whole report.

Always state the duration and the cost estimate, and name every permission denial: a denial means
the fence stopped the child from doing something, and the user should know what.

## 3. Gate G4 — here, not in the child

The child cannot ask anyone anything, so it ends where the gate begins. Present the gate now,
exactly as `SKILL.md` "Phase 3: STOP at Gate G4" defines it, and wait for the choice. Fixes the
user approves are made in **this** session, the way that phase describes. The child never fixes
a finding: it may write only its report and its partial-state file under `docs/reviews/`, and
edits to code or configuration files are refused in its session.
