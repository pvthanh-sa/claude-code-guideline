# Offload — work on another account's token

Two ways in, one token file:

| | What runs on the offload token | Entry point | Runner |
|---|---|---|---|
| **Chat** | Any request, turn by turn, like chatting in your session | `/offload [--model M] [--effort E] <request>` | `chat.sh` → `chat.py` |
| **Pipeline stage** | A whole `/infra-review` or `/infra-document` run, fenced for that stage | `--offload` on the stage | `run.sh` |

Both read the token through `identity.sh`, so they cannot disagree about which credential a child
may use: it refuses a missing, empty or placeholder file, creates a mode-600 template when the file
is absent, and removes every variable that outranks the token (`ANTHROPIC_API_KEY`,
`ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_PROFILE`, the Bedrock/Vertex/Foundry switches).

## Chat — `/offload`

> Usage guide, including an admin session driving an implement session: [`knowledge/offload-guide.md`](../../knowledge/offload-guide.md).

You choose two things, the model and the effort; the skill does the rest.

```
/offload                                       # menu: pick model + effort, then a short how-to
/offload --model fable --effort high           # same, without the menu
/offload --model fable --effort high <request> # start and send the first request at once
```

Then keep chatting as usual — every message goes to the worker. "offload thế nào rồi?" shows the
status, "dừng offload" returns to your own session. Each time it starts, the skill checks the token
file locally, proves the token and the model/effort with a tiny request, and prints a short
how-to.

Your session is the relay; a headless worker does the work in the directory your session was
started in, loading what your session loaded (`CLAUDE.md`, settings and their deny rules, skills,
agents, MCP servers from `.mcp.json` and from your `--mcp-config`/`--add-dir`/`--plugin-dir`
launch flags, memory). Your session shows the worker's answer verbatim. The worker keeps its own
conversation, so a follow-up continues where it left off.

**Stopping.** Nothing runs between turns: each turn is a process that ends with its answer, so a
finished conversation costs nothing and needs no clean-up, and a new session starts without one.
"dừng offload" (`--end`) only makes this session forget its worker conversation and answer your
messages itself again; use it to go back to chatting here, or to start a fresh worker for a new
topic.

**First request.** The skill starts the worker either fresh (`--new`, nothing but your request) or
as a copy of your whole conversation (`--fork`), so "do what we discussed" works. A fork costs the
offload account about the size of your conversation once (a ~150k-token conversation forked on
Fable: ~167k tokens, estimate $2.5). It forks when the request leans on the conversation.

**Runner flags** (the skill uses them; you can run them by hand): `--status` shows, locally and for
free, whether the token file is in place, this session's effort and the current conversation;
`--check` proves the token and that the account can use the chosen model at that effort, with one
tiny request; `--end` forgets the conversation.

**What stays in your session, and why.** It offloads unless the result would be worse than here:

- a person is needed **during** a turn — an interactive login, a password or TTY prompt, steering
  a live process (questions *between* turns are fine: the worker ends its turn and asks);
- it needs your account's own things — claude.ai connectors and Artifacts are switched off in the
  worker (`ENABLE_CLAUDEAI_MCP_SERVERS=false`, and the account-bound tools are denied), because on
  the offload token they would act as the offload account;
- it is an interview — `/spec-architect` headless writes a spec marked `DRAFT — Phase 1 not
  interviewed`;
- it depends on something only your session sees — a pasted image not on disk, a directory added
  with `/add-dir` mid-session;
- it has a better path — `/infra-review` and `/infra-document` use their own `--offload`.

This session does it itself, without leaving relay mode, and says so in one line. It can also
do just the blocking step (the login, the MFA) and hand the rest to the worker. What it did is
kept as a short note, facts only and never a secret, and the next request to the worker starts
with that note, so the worker knows what was already done.

**What differs from chatting in your session.**

- A command that would have asked for approval is refused and listed in the summary; approve it for
  the next turn with `--allow 'Bash(<command>:*)'`. `git push`, PR create/merge, `terraform
  apply/destroy/import`, state changes and deploys are refused outright and left to you.
- You see nothing until the turn ends. Stopping the background task stops the worker: the launcher
  forwards SIGTERM/SIGINT/SIGHUP, and a launcher killed outright takes the worker with it
  (`PR_SET_PDEATHSIG`).
- One turn at a time per conversation; a second request while one runs is refused, not queued by
  the runner (the skill queues it).
- Each turn is a new process: about 40k tokens of context on the offload account, mostly cached
  after the first turn. The summary shows the turn's own tokens and estimate.
- The worker's browser (Playwright MCP) gets a profile of its own per directory, refreshed before
  each turn from that directory's session profile: same logins, and no `Browser is already in
  use` when a session's browser holds the default profile. Two workers in one directory at once:
  the second runs isolated.
- The worker starts as a top-level session: the calling session's id, messaging socket and
  nesting markers are removed from its environment.

**Where things are.** Answers, readable traces and raw streams:
`~/.local/state/claude-offload/<project>/chat-<time>-<id>-tNN.{md,log,jsonl}`. Follow a running turn
with `tail -f` on the `.log` the launcher prints. The conversation each calling session continues:
`~/.local/state/claude-offload/chat/<session-id>.json`. Worker transcripts sit in
`~/.claude/projects/<dir>/` like any session's.

Measured 2026-11-16 (Claude Code 2.1.325): `--check` with Fable/high in 6 s; a new turn, its
continuation (the worker remembered the previous turn without reading files), a turn ending in a
question, the lock refusing a concurrent turn, a fork answering from the calling conversation, and
the worker stopping under SIGTERM and SIGKILL of the launcher. Your own `~/.claude.json` account and
`~/.claude/.credentials.json` were byte-identical before and after.

## Pipeline stages — `--offload`

`/infra-review` and `/infra-document` accept an optional `--offload` flag. With it, the stage runs
in a **separate headless Claude Code process** that authenticates with a second account's token,
and your session only starts it and presents the gate. Without the flag nothing changes, and the
instructions for this mode are not even read.

```
/infra-review environments/dev --deep --live --offload
/infra-document environments/dev --offload
```

Use it when a stage would cost more than your session has left. A full review is about 700k
tokens; with `--offload` your session spends a few thousand on starting the run and reading the
report.

Only these two stages are offloadable. They read the stack and write a report or documentation,
and need nobody mid-run. `/spec-architect` interviews you, `/iac-implement` writes infrastructure
code and stops for your approval, and the remaining stages are light; none of them belongs in a
process you are not watching.

## One-time setup

> On a new machine, an agent can do the chat part for you: point it at `knowledge/offload-guide.md` §2.

1. With the second account: `claude setup-token`. It prints a long-lived token and stores nothing.
2. Put it in `~/.claude-review.env`, outside every repository:
   ```
   CLAUDE_CODE_OAUTH_TOKEN=<the token>
   ```
   then `chmod 600 ~/.claude-review.env`. This is the file `review.sh` already uses.
3. For chat: link the skill into `~/.claude/skills/` (the install loop of
   `knowledge/pipeline-usage-guide.md` §1 includes it) and prove the token with `/offload --check --model fable --effort high` in any session (or
   `.claude/offload/chat.sh --check --model fable --effort high`).
4. For pipeline stages, prove it on this machine: `~/.claude/skills/infra-review/../../offload/run.sh --selftest`
   (or the same path inside the guideline repository, `.claude/offload/run.sh --selftest`).

## What the self-test proves

It checks the disk, not what the child says: the token authenticates, the Workflow tool runs in
print mode, an edit to a `.tf` file is refused, a documentation file can be written, and
`git add` is refused. Run it after upgrading Claude Code; print mode is the part of the CLI most
likely to change.

## What the child can and cannot do

- It loads the project the same way your session does: `CLAUDE.md`, project settings and their
  deny rules, skills, agents, MCP servers, memory. It runs the unchanged stage skill.
- It cannot ask a question. Where the skill stops at a human gate, the child ends and your
  session presents the gate.
- Both stages write their output with the Write and Edit tools, pre-approved under `docs/`
  (`/infra-document` also for `README.md`). The child is told which files its stage may write.
- Write and Edit are refused for code and configuration file types: `.tf`, `.tfvars`, `.hcl`,
  `.yml`, `.yaml`, `.sh`, `.py`, `.js`, `.ts`, `.tpl` and `.j2`.
- The Bash verbs that change git history, Terraform state or cloud resources are denied.
  Reading stays possible: `terraform plan`, `terraform state list` and `terraform state show`
  work as they do inline (the `--live` pass needs them); `state pull`, which prints the state,
  does not.
- With `--live`, raw `aws` reads under the project's read-only profile are pre-approved, and the
  full-access backend profile is refused for raw `aws` calls. Inline you would approve those
  reads one by one; headless there is nobody to ask, and a refused read is a thinner live pass.
- For `/infra-review`, the launcher runs the skill's Phase 0 (workflow script check) itself,
  before any token is spent, and gives the child read access to the directory holding the
  workflow script. Without that access the child's `scriptPath` call is refused as "outside the
  working directory" and it falls back to passing the whole script inline (seen 2026-11-15).

## Reading the summary

```
== offload: infra-review — COMPLETE (exit 0) in 5m30s
cost (client-side estimate, not a bill): $1.92 — … · turns 14
permission denials: 0
output files verified on disk: 2 (docs/reviews/<env>-<date>.md, docs/reviews/.partial-<env>.json)
scope: LIMITED (by --only) — ran cost; NOT EXAMINED: security, infra — this is no go/no-go for the stack
```

- `COMPLETE` means the run did everything it was asked to. A review limited with `--only` is
  complete; its `scope:` line says what was left unexamined, and its recommendation is `partial`.
- `PARTIAL` means something that was asked for did not finish.
- `COMPLETE — WITH n REFUSED COMMAND(S)` means it finished, but n commands that an inline run
  would have asked you to approve were refused. The run may have seen less than an inline one;
  the summary names the commands.
- `INCOMPLETE` means the child said it was done but the launcher did not find its files on disk.
- `in 23m10s (model time 21m40s)`: wall-clock time, and the part of it the model was working.
- `output files verified on disk` is the launcher's own check, not the child's claim.

The Bash fence is a list, not a proof. It stops a slip; it would not stop a determined shell
command. The project's own deny rules and the stage skill's "never apply" rule sit on top of it.

> **Why the write tools are not simply removed for a review.** That was the first design, and it
> failed on its first real run (2026-11-14): the skill saves its report with `cat > docs/reviews/…`,
> and with Write and Edit disabled the auto-mode check refused that command as working around a
> disabled tool. The review ran for five minutes and left no report. A stage is made safe by
> denying what it must not touch, not by taking away the tool it needs for its one legitimate
> write.

## Where the output goes

`~/.local/state/claude-offload/<project>/<stage>-<timestamp>.{md,json,log}` — the child's full
answer, its raw JSON result, and a progress log with a line every 30 seconds. Not `/tmp`: these
are the record of what the run cost and did. The stage's own files (`docs/reviews/…`,
`docs/infrastructure.md`, diagrams) are written in the project as usual.

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `CLAUDE_OFFLOAD_ENVFILE` | `~/.claude-review.env` | File holding the token (both runners) |
| `CLAUDE_OFFLOAD_STATE_DIR` | `~/.local/state/claude-offload` | Where results and logs go (both runners) |
| `OFFLOAD_MODEL` | `opus[1m]` | Stage runner: model of the child's main loop. Reviewer agents keep their own. |
| `OFFLOAD_EFFORT` | `xhigh` | Stage runner: effort of the child's main loop |
| `OFFLOAD_TIMEOUT_SECONDS` | `10800` | Stage runner: wall-clock limit; the child gets SIGINT |
| `OFFLOAD_CHAT_TIMEOUT_SECONDS` | `3600` | Chat: wall-clock limit of one turn |
| `OFFLOAD_CHAT_ANSWER_CHARS` | `16000` | Chat: longest answer printed in full; the rest stays in the `.md` |

## Things to know

- **Fixed cost per run.** Starting a child loads the project context, about 30k tokens, before it
  does anything. Offload whole stages, not small questions.
- **The cost figure is an estimate** computed by the CLI. On a subscription token it is not a
  bill; usage counts against that plan's limits.
- **Credentials that outrank the token are removed** from the child's environment
  (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_PROFILE`, the Bedrock/Vertex/Foundry
  switches). An invalid token fails with 401; it never falls back to your own login.
- **`--live` needs valid AWS sessions before it starts.** The launcher checks the read-only
  profile from `.mcp.json` and the backend profile from `<target>/backend-*.hcl`, and refuses to
  start, naming the profile, when either session has expired. Inline you would log in when the
  first call failed; a headless run cannot wait for you.
- **See what a run would do without starting it:** add `--dry-run` before `--`. Every pre-flight
  check runs (stage, workflow script, AWS sessions for `--live`) and nothing is launched.
- **The child must not start its own "wait" commands.** Measured 2026-11-15: a full review wrote
  its report after 23 minutes, then the process stayed open 68 more because the child had started
  a background watcher to wait for the workflow. The headless contract now forbids that. If a
  run's wall-clock time is far above its model time, look for this.
- **The file can be edited while a run is in progress.** The script is one brace group, so bash
  has read all of it before it starts.
- **Whose token.** Anthropic documents `setup-token` for a subscriber's own scripts and CI. Use a
  token whose account is meant for this work.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `refusing to run: … did not exist — a template was created` | No token file. Paste the token over the placeholder in the template. See setup. |
| `/offload: the previous turn of this conversation is still running` | One turn at a time. Wait for the answer, or stop the background task. |
| `/offload` answers miss something a connector would show | claude.ai connectors are off in the worker on purpose; that request belongs in your session. |
| `the pre-flight probe failed` + `401` | Token expired or revoked: `claude setup-token` again. |
| Probe fails naming the model | That account cannot use `opus[1m]` at `xhigh`: set `OFFLOAD_MODEL=opus OFFLOAD_EFFORT=high`. |
| `PARTIAL` | A reviewer did not finish. Run the same command again; the skill resumes from `docs/reviews/.partial-<env>.json`. |
| `permission denials: N` | The fence refused something. The summary names it; if the stage legitimately needs it, widen the fence in `run.sh` deliberately. |
| `INCOMPLETE — … output files are missing or stale` | The child reported success but the launcher did not find its files on disk, or they predate the run. Read the result file; do not treat the stage as done. |
| Exit 124 | `OFFLOAD_TIMEOUT_SECONDS` reached. The log shows how far it got. |
