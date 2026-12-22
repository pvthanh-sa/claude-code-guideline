# Offload guide — working on the company account's token

How to use `/offload`, for you and for a Claude session acting as **admin** that hands work to an
**implement** session. If you are that admin session, read §1, §4 and §5; the rest is reference.

`/offload` makes a session relay its work to a headless worker that runs on the company account's
token (`~/.claude-review.env`). The worker runs in the same directory and loads what the session
loaded: `CLAUDE.md`, settings and their deny rules, skills, agents, MCP servers, memory. The session
shows the worker's answers verbatim. Follow-up messages continue the same worker conversation.
The session's own account pays only for relaying.

## 1. The one rule: only the user can start `/offload`

`/offload` is **user-invoked only**, and only what the user **types** into a session can start it:

- A model cannot invoke it. The skill is `disable-model-invocation: true`, so spending a second
  account stays a human decision.
- A message from another session cannot start it either. Cross-session messages (`SendMessage`)
  arrive as text inside `<cross-session-message …>`, and a slash command inside one is not run.

So the admin session **prepares the line and the user types it** into the implement session. That
happens once. After it, the admin drives the implement session by message (§5).

## 2. Setup on a machine (an agent can run this)

Give this section to Claude on the new machine: "set up the offload skill following
`knowledge/offload-guide.md` §2". Every step checks first and changes nothing when it is already
done, so it is safe to run again. Tested on Linux; on macOS the skill runs but the session-flag
inheritance, the kill-with-launcher guard and the "đang chạy" indicator need `/proc` and are
skipped.

1. **Tools.** `claude --version` (2.1.325 or later), `python3 --version`, `git --version`. Stop and
   report anything missing.
2. **The guideline repository.** Find the clone (usually `~/Documents/Devops/claude-code-guideline`);
   if there is none, ask the user for the URL and clone it. Call its path `GUIDE` below.
3. **Link the skill**, so it works in every directory:
   ```bash
   mkdir -p ~/.claude/skills
   ln -sfn "$GUIDE/.claude/skills/offload" ~/.claude/skills/offload
   readlink -f ~/.claude/skills/offload/SKILL.md     # must print a path inside $GUIDE
   ```
4. **The token file.** Run `bash "$GUIDE/.claude/offload/chat.sh" --status`. If the file is
   missing it creates `~/.claude-review.env` (mode 600) with a placeholder and says so.
   **The agent stops here and hands over to the user**, because only the user can do this part:
   `claude setup-token` opens a browser sign-in, which must be done **as the company account**.
   The user pastes the printed token over the placeholder. The agent never reads, prints, copies
   or asks for the token.
5. **Prove it** after the user says it is in place:
   `bash "$GUIDE/.claude/offload/chat.sh" --check --model fable --effort high` must print
   `offload check — OK`. A `401` means the token is wrong or expired; another model name means that
   account cannot use Fable, so try `--model opus`.
6. **Status line.** Read `~/.claude/settings.json`. If it has no `statusLine`, add the block from
   §3 "Knowing it is on" (keep every other key). If it already has one, do not overwrite it. Show
   the user both and ask whether to replace theirs or call `statusline.py` from their script.
7. **Routing hook.** In the same file, add under `hooks.UserPromptSubmit` (merge with any
   existing entries):
   ```json
   { "hooks": [ { "type": "command", "timeout": 5,
       "command": "python3 -I \"$(readlink -f ~/.claude/skills/offload)/../../offload/route-reminder.py\"" } ] }
   ```
   It reminds the session to route each message while relay mode is on, and prints nothing
   otherwise. Without it, a long relay drifts into the session answering everything itself.
8. **Optional, the browser.** If the user reads web pages through Playwright MCP, set it up with
   `knowledge/playwright-mcp-setup.md` ("For an agent setting this up").
9. **Hand over.** Tell the user to restart Claude Code, or run `/reload-skills` in an open session,
   then type `/offload`. The agent does not type it for them: the skill is user-invoked only (§1).

For the admin → implement flow (§4), also:

- **Name the sessions**, because names are the addresses for messages: start them with
  `claude -n <name>` or run `/rename <name>` inside. `ListAgents` shows every session's name.
- **Run both in the same permission mode** (both `auto`). A session in a different mode holds
  cross-session messages until its user approves them.

## 3. On your own: you type, the worker works

```
/offload                                  ← menu: pick the model and the effort
/offload --model fable --effort high      ← the same without the menu
```

Each time it starts, the skill checks the token file, proves the token and the model/effort with a
tiny request (a few seconds), and prints a short how-to. Then you chat as usual:

- each message goes to the worker, and its answer shows here verbatim;
- a slash command must follow `/offload`: `/offload /iac-implement envs/dev`. Typed alone, it runs
  in this session;
- `/offload --model … --effort …` switches the model or effort and keeps the conversation;
- `opus`, `fable`… mean the newest version Claude Code knows, resolved again at every turn: after an
  update of Claude Code the same conversation answers on the new version. To stay on one version, give
  its full id: `--model claude-opus-5-5`. The status line shows the version of the last turn;
- "offload thế nào rồi?" shows the status, and "dừng offload" returns to normal chatting.

**Knowing it is on.** The status line under the prompt shows `⇄ offload · <model> · <effort> ·
lượt <n>`, plus `· đang chạy…` while a worker turn runs, and nothing when offload is off. It is
`.claude/offload/statusline.py`, configured once in `~/.claude/settings.json`:

```json
"statusLine": {
  "type": "command",
  "command": "python3 -I \"$(readlink -f ~/.claude/skills/offload)/../../offload/statusline.py\"",
  "refreshInterval": 5
}
```

It reads only local state (about 60 ms, no tokens, no network), so it is right after a resume too:
the line follows the session id, not anyone's memory.

Nothing needs stopping when you are done. Between turns no worker is running, and a new session
starts without a conversation. "dừng offload" is only for going back to chatting in this session,
or for starting a fresh worker on a new topic.

## 4. Admin → implement: the flow

```
 admin session ──(1) hands the user one line──▶ user types it into the implement session
       │                                                     │
       │ (2) SendMessage: the task                           ▼
       └───────────────────────────────────────▶ implement session ──▶ worker (company token)
                                                             │
 admin session ◀──(3) SendMessage: "offload answer — …"──────┘
```

**(1) The line for the user**, only when offload is not on yet in the implement session:

```
▶ Gõ vào session <implement-session-name>:
/offload --model <fable|opus|sonnet|haiku> --effort <low|medium|high|xhigh|max>
```

The user only chooses the model and the effort. The admin may recommend a pair with one line of
reasoning, but the user decides. Nothing about the admin is registered: once offload is on, the
admin just sends its tasks.

**(2) Sending a task.** `SendMessage` to the implement session's name. The first line should be the
task itself. The text is passed to the worker verbatim, so write it as you would brief a capable
engineer in that repository. A slash command works here too (`/iac-implement envs/dev`), because
the worker receives it as typed input.

**(3) The answer** comes back as a cross-session message starting with
`offload answer — <status> — <model> · turn <n>`, then what changed on disk, any refused commands,
and the worker's answer:

| Status | What the admin does |
|---|---|
| `DONE` | Read the answer and send the next task, or report to the user. |
| `NEEDS YOUR ANSWER` | The worker asked something. Answer it in the next message if you know; if only the user knows, ask the user. |
| `BLOCKED` | Something outside the worker's control (a login expired, a tool missing). Tell the user what. |
| done in the relay session | The worker would have done it worse (§6), so the implement session did it itself; the answer says what it did. If it needs the user in person (a login, MFA), it says so; tell the user. |
| `FAILED` / `TIMED OUT` | Tell the user with the reason given. Do not retry in a loop. |
| queued | A turn was still running; the task is sent when it finishes. |

The implement session also shows every answer to the user, so the user can follow along there.

**Stopping.** Send "dừng offload". The implement session ends the relay and answers you that it did.

## 5. What the admin must not do

- **Do not send `/offload …` by message.** It is not run. The user types it (§1).
- **Do not approve a refused command.** When the worker was refused a command, only the user, in the
  implement session, can allow it. Permission decisions do not cross sessions. The implement
  session tells you when the user's approval is needed there; pass that on to the user.
- **Do not send the next task before the answer to the last one.** One turn runs at a time, and a
  task sent during a turn is queued behind it.
- **Do not ask for anything irreversible to be done.** `git push`, PR create/merge,
  `terraform apply/destroy/import`, state changes, a real `ansible-playbook` run, deploys and
  messages are refused in the worker and left to the user with the exact command. This is the
  pipeline's "the human runs it", unchanged.
- **Do not message sessions that are not part of the flow.** A session with offload on relays any
  task it is sent, on the company account.

## 6. What the worker does differently from a session

The skill routes a request to **this session instead of the worker** when the worker would do it worse:

- it needs a person **during** a turn: an interactive login, a password or TTY prompt, steering a
  live process. Questions between turns are fine;
- it needs the session account's own things: claude.ai connectors (Slack, Gmail, ClickUp, Docs…),
  Artifacts. They are switched off in the worker, because on the company token they would act as
  the company account;
- it is an interview: `/spec-architect` headless writes a spec marked
  `DRAFT — Phase 1 not interviewed`;
- it depends on something only the session can see: a pasted image not on disk, a directory added
  with `/add-dir` mid-session.

This session does it itself, without leaving relay mode, and says so in one line. It can also
do just the blocking step (the login, the MFA) and hand the rest to the worker. What it did is
kept as a short note, facts only and never a secret, and the next request to the worker starts
with that note, so the worker knows what was already done.

Otherwise the worker works as a session would, pipeline stages included:
`/offload /infra-review envs/dev --deep` runs the review in the worker, which stops at G4 and asks
in its answer; the go / fix / no-go is the next message. A slash command must open the prompt, so
it is never the first turn of a fork. Some things to know:

- **Approvals.** A command that would have asked for approval is refused and listed instead. With
  the user's yes, it is allowed on the next turn.
- **Browser (Playwright MCP).** It works. The worker gets its own browser profile per directory,
  refreshed before each turn from that directory's session profile. So it keeps the same site logins
  and does not collide with a browser a session already has open. Without this, Playwright MCP would
  open the very profile the session holds and fail with `Browser is already in use`. If two workers
  run in one directory at once, the second one's browser runs isolated, without logins. The answer
  header's `browser` line says which it got.
- **Context.** The first request starts a fresh worker, or a copy of the whole session conversation
  when the request leans on it. A copy costs the company account about the size of that
  conversation, once (~150k tokens forked on Fable: ~167k tokens, estimate $2.5). Later turns cost
  about 40k tokens of context each, mostly cached.
- **Visibility.** Nothing is visible until a turn ends. Each turn's trace is written as it runs:
  `tail -f` the `.log` path the run prints.

## 7. What has been verified

Measured 2026-11-16 on Claude Code 2.1.325, against the real company token:

- token file refusals (missing → template, empty, placeholder) and `--check` with Fable/high (6 s);
- a new turn, a continued turn that remembered the previous one, a turn ending in a question;
- one turn at a time: a concurrent request is refused;
- a copied (forked) conversation answering from the calling session's context;
- stopping the launcher stops the worker, for SIGTERM and for SIGKILL, with nothing left running;
- the session's own `~/.claude.json` account and `~/.claude/.credentials.json` unchanged;
- Playwright: with the session's browser holding its profile, the old behaviour failed with
  `Browser is already in use`; with the worker's own profile, the page was read;
- **admin → implement**: a background session started with
  `/offload --model haiku --effort low` received a task by `SendMessage`, relayed it
  to the worker, and sent `offload answer — DONE — haiku · turn 1` with the answer back to the admin.

Not exercised yet: the menu path (`/offload` with no tags), and a refused command approved through
the implement session.

## 8. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `/offload` is not in the `/` list | Skill not linked, or the session predates it: link it (§2), then `/reload-skills`. |
| `refusing to run: … did not exist — a template was created` | Paste the token over the placeholder in `~/.claude-review.env`. |
| `FAILED — … 401` | Token expired or revoked: `claude setup-token` again as the company account. |
| `FAILED — … 429` | The company account is out of usage for now. It says when it resets. |
| The admin's messages are never relayed | Offload is not on in that session (its status line shows it): the user types `/offload` there. Or the two sessions run in different permission modes (§2): a session in another mode holds messages for approval. |
| `the previous turn of this conversation is still running` | One turn at a time. Wait for the answer. |
| An answer is missing what a connector would show | claude.ai connectors are off in the worker on purpose. That task belongs in a session. |
| Offload is on but the session answers things itself | The routing hook (§2 step 7) is missing, or the session predates it: add it, restart, type `/offload` again. Every answer kept in the session should start with "Làm ở session này". |
| `browser … isolated` in the header | Two workers in one directory at once; this one ran without stored logins. |

## 9. Where things are

| What | Where |
|---|---|
| The skill | `.claude/skills/offload/SKILL.md` |
| Runner, token check, launcher internals | `.claude/offload/` (`chat.sh`, `chat.py`, `identity.sh`; `README.md` for details) |
| Each turn's answer, readable trace, raw stream | `~/.local/state/claude-offload/<project>/chat-<time>-<id>-tNN.{md,log,jsonl}` |
| Which conversation a session continues | `~/.local/state/claude-offload/chat/<session-id>.json` |
| Worker transcripts | `~/.claude/projects/<dir>/`, like any session's |
| Worker browser profiles | `~/.cache/ms-playwright-mcp/offload-<hash>` |
