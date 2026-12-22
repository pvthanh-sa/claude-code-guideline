# Offload — work on another account's token

`/offload` relays your session's work to a headless worker that runs on a second account's token:
any request, turn by turn, like chatting in your session. Runner: `chat.sh` → `chat.py`; token
handling in `identity.sh`; `statusline.py` and `route-reminder.py` are the status line and the
routing hook.

> Usage guide, including an admin session driving an implement session and agent-runnable setup:
> [`knowledge/offload-guide.md`](../../knowledge/offload-guide.md).

## Using it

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
launch flags, memory, and read access to `~/.claude/workflows`). Your session shows the worker's
answer verbatim. The worker keeps its own conversation, so a follow-up continues where it left off.

**Pipeline stages run the same way.** `/offload /infra-review envs/dev --deep` or
`/offload /infra-document envs/dev`: the worker runs the unchanged stage skill, stops at the gate and
asks in its answer; your go / fix / no-go is the next message, so approved fixes are made on the
offload account too. A slash command runs only when it opens the prompt, so it is sent fresh or
into the continued conversation, never as the first turn of a fork (`chat.sh` refuses that).

**Stopping.** Nothing runs between turns: each turn is a process that ends with its answer, so a
finished conversation costs nothing and needs no clean-up, and a new session starts without one.
"dừng offload" (`--end`) only makes this session forget its worker conversation and answer your
messages itself again.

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
  with `/add-dir` mid-session.

This session does it itself, without leaving relay mode, and says so in one line. It can also
do just the blocking step (the login, the MFA) and hand the rest to the worker. What it did is
kept as a short note, facts only and never a secret, and the next request to the worker starts
with that note, so the worker knows what was already done.

## What differs from chatting in your session

- A command that would have asked for approval is refused and listed in the summary; approve it for
  the next turn with `--allow 'Bash(<command>:*)'`. `git push`, PR create/merge, `terraform
  apply/destroy/import`, state changes and deploys are refused outright and left to you. The list
  guards against a slip, not an adversary: the worker has the capabilities of an auto-mode
  session, and the auto-mode classifier and the project's deny rules apply on top.
- You see nothing until the turn ends. Stopping the background task stops the worker: the launcher
  forwards SIGTERM/SIGINT/SIGHUP, and a launcher killed outright takes the worker with it
  (`PR_SET_PDEATHSIG`).
- One turn at a time per conversation; a second request while one runs is refused, not queued by
  the runner (the skill queues it).
- Each turn is a new process: about 40k tokens of context on the offload account, mostly cached
  after the first turn. The summary shows the turn's own tokens and estimate (client-side, not a
  bill; on a subscription token usage counts against that plan's limits).
- A credential that would outrank the token (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`,
  `ANTHROPIC_PROFILE`, the Bedrock/Vertex/Foundry switches) is removed from the worker's
  environment. An invalid token fails with 401; it never falls back to your own login.
- An expired AWS session (an `--live` review, any `aws` call) comes back as a blocked turn: log in
  in your session, then send the request again.
- The worker's browser (Playwright MCP) gets a profile of its own per directory, refreshed before
  each turn from that directory's session profile: same logins, and no `Browser is already in
  use` when a session's browser holds the default profile. Two workers in one directory at once:
  the second runs isolated.
- The worker starts as a top-level session: the calling session's id, messaging socket and
  nesting markers are removed from its environment.

## Where things are

Answers, readable traces and raw streams:
`~/.local/state/claude-offload/<project>/chat-<time>-<id>-tNN.{md,log,jsonl}`, owner-only. Follow a
running turn with `tail -f` on the `.log` the launcher prints. The conversation each calling
session continues: `~/.local/state/claude-offload/chat/<session-id>.json`. Worker transcripts sit in
`~/.claude/projects/<dir>/` like any session's.

## Settings

| Variable | Default | Meaning |
|---|---|---|
| `CLAUDE_OFFLOAD_ENVFILE` | `~/.claude-review.env` | File holding the token |
| `CLAUDE_OFFLOAD_STATE_DIR` | `~/.local/state/claude-offload` | Where answers, logs and conversations go |
| `OFFLOAD_CHAT_TIMEOUT_SECONDS` | `10800` | Wall-clock limit of one turn (a full `--deep` review fits) |
| `OFFLOAD_CHAT_ANSWER_CHARS` | `16000` | Longest answer printed in full; the rest stays in the `.md` |

## Troubleshooting

| Symptom | Cause |
|---|---|
| `refusing to run: … did not exist — a template was created` | No token file. Paste the token over the placeholder in the template. See `knowledge/offload-guide.md` §2. |
| `FAILED — … 401` | Token expired or revoked: `claude setup-token` again, as the offload account. |
| `--check` fails naming the model | That account cannot use the model at that effort: pick another. |
| `the previous turn of this conversation is still running` | One turn at a time. Wait for the answer, or stop the background task. |
| `a slash command cannot open a forked conversation` | Send it fresh (`--new`) or into the continued conversation. |
| Answers miss something a connector would show | claude.ai connectors are off in the worker on purpose; that request belongs in your session. |
| A review comes back with refused `aws` reads | Approve them for the next turn (`--allow`), or log in first if the session had expired. A partial review resumes from `docs/reviews/.partial-<env>.json` when run again. |

Measured 2026-11-16 (Claude Code 2.1.325): `--check` with Fable/high in 6 s; a new turn, its
continuation (the worker remembered the previous turn without reading files), a turn ending in a
question, the lock refusing a concurrent turn, a fork answering from the calling conversation, and
the worker stopping under SIGTERM and SIGKILL of the launcher. Your own `~/.claude.json` account and
`~/.claude/.credentials.json` were byte-identical before and after.
