# Playwright MCP — disk-efficient setup (for Claude Code / AI agent)

> Purpose: anything (AI or human) that reads this can set up Playwright MCP **correctly and without
> wasting disk**.
> Machine context: Linux, **Microsoft Edge** already installed (`/usr/bin/microsoft-edge`) and Node ≥ 18.
> Use case: let the agent open a web page itself (e.g. a staging Angular SPA), read console/network,
> take snapshots — "self-check".

## TL;DR — one command, once, for EVERY repo

```bash
claude mcp add -s user playwright -- npx @playwright/mcp@latest --browser msedge --ignore-https-errors \
  --output-dir "$HOME/.cache/ms-playwright-mcp/output"
```

- `-s user` = **user** scope → configure **once**, applies to all projects (NO per-repo re-setup).
- `--browser msedge` = use the **system-installed Microsoft Edge** → **downloads no browser** (0 MB).
- `--ignore-https-errors` = skip cert errors (handy for staging/self-signed).
- `--output-dir` = page snapshots, console logs and screenshots go **outside every repository**.
  Without it they are written into `.playwright-mcp/` in the directory Claude runs in — the repo.
  See the pitfall below.

After adding: **restart the Claude Code session** to load the server (new config doesn't apply to the
already-running server of the current session).

**Already set up without `--output-dir`?** Replace the entry, then restart your sessions:

```bash
claude mcp remove -s user playwright
claude mcp add -s user playwright -- npx @playwright/mcp@latest --browser msedge --ignore-https-errors \
  --output-dir "$HOME/.cache/ms-playwright-mcp/output"
```

## For an agent setting this up (in any repo, on any machine)

Do these in order. Each step is safe to repeat, and a step that finds the work already done
changes nothing.

1. `claude mcp get playwright`. If it shows `Scope: User config` and Args containing both
   `--browser msedge` and `--output-dir`, the machine is set up: every repo already uses it.
   Go to step 4.
2. `microsoft-edge --version`. If Edge is missing, read "Why `msedge`" below before picking
   another browser.
3. Add the user entry with the TL;DR command, or replace it with the commands just above it. Then
   run `mkdir -p "$HOME/.cache/ms-playwright-mcp/output"`.
4. Look at the current repo's `.mcp.json`. A `playwright` entry there **overrides** the user entry
   for this repo, so give it the same flag: append
   `"--output-dir", "${HOME}/.cache/ms-playwright-mcp/output"` to its `args`. Claude Code expands
   `${HOME}`, so the file stays valid for anyone it is shared with. Do not add a `playwright` entry
   to a repo that has none: the user entry already covers it.
5. Tell the user to **restart the session**. The running server keeps its old arguments, and an
   agent cannot restart its own MCP server.
6. After the restart, verify. Use the browser once, then check that
   `git status --short | grep playwright` prints nothing and a new file appeared in
   `~/.cache/ms-playwright-mcp/output`.
7. A `.playwright-mcp/` directory already in the repo is left over from before. Ask the user before
   deleting it: it may hold screenshots someone wants.

## Where everything lives (storage model)

| Component | Location | Per-repo? | Note |
|---|---|---|---|
| Browser | system Edge (or `~/.cache/ms-playwright/` if you install one) | ❌ Machine-wide | With `--browser msedge` → uses system Edge, **downloads nothing** |
| `@playwright/mcp` package | `~/.npm/_npx/<hash>/` (~19M) | ❌ Machine-wide | npx cache, downloaded once, reused forever |
| MCP config | `~/.claude.json` (user scope) | ❌ Once for all | A few hundred bytes |
| Browser profile | `~/.cache/ms-playwright-mcp/mcp-<browser>-<hash>` | ✅ **One per working directory** | `<hash>` = first 7 hex of `sha256(<working dir>)`. Holds cookies and logins; 15–150 MB each |
| Output (snapshots, console logs, screenshots) | `--output-dir` (above); **default: `<working dir>/.playwright-mcp/`** | ✅ Inside the repo by default | Timestamped files, written on every navigation |

**Common misconception:** "each repo must reinstall the browser." WRONG — the browser lives in the
shared per-user cache, not duplicated per repo. And `--browser msedge` downloads no browser at all.
What *is* per repo is the browser **profile** (logins and cookies), created the first time a repo's
session opens the browser.

## PITFALL — don't do this (wastes ~650 MB for nothing)

```bash
npx playwright install chromium   # ❌ NOT needed when using --browser msedge
```
This pulls ~650 MB into `~/.cache/ms-playwright/` (`chromium-*` ~382M + `chromium_headless_shell-*` ~264M
+ `ffmpeg-*` ~5M) plus an npx `playwright` entry (~19M) — **all of it is waste** if you use system Edge.
Only install chromium if you **deliberately** want a bundled browser (e.g. a machine with no Edge/Chrome).

## PITFALL — snapshots land inside the repo (without `--output-dir`)

Every `browser_navigate` writes a page snapshot (`page-<time>.yml`, ~80 KB) and console logs into
`.playwright-mcp/` in the working directory. In a repository that means:

- untracked files in `git status`, one `git add -A` away from a commit — and a snapshot holds what
  the page showed, which on a staging app behind auth is data you did not mean to commit;
- stray `.yml` files that `yamllint`, `ansible-lint` and `checkov` pick up in IaC repos.

`--output-dir` outside every repository removes the problem. If a repo already has
`.playwright-mcp/`, delete it (`rm -r .playwright-mcp`) once the setup is fixed.

## PITFALL — one profile, one browser at a time

A profile can be open in only one browser. Because the profile is chosen by working directory, a
**second** Claude session in the **same directory** that opens the browser while the first one has
it open fails with:

```
Browser is already in use for ~/.cache/ms-playwright-mcp/mcp-msedge-<hash>, use --isolated to run multiple instances of the same browser
```

Sessions in different directories never collide. In the same directory:

- **Close the browser in the other session** (`browser_close`, or end that session) — the usual fix.
- **A second session that needs no logins:** start it with `PLAYWRIGHT_MCP_ISOLATED=true claude …`.
  Its browser keeps the profile in memory and never touches the one on disk. Do **not** put
  `--isolated` in the user config: every session would lose its stored logins.
- **`/offload` workers handle this themselves:** each worker gets its own profile
  (`~/.cache/ms-playwright-mcp/offload-<hash>`), refreshed before every turn from the directory's
  session profile, so it keeps the logins and never collides with a session's browser. See
  `knowledge/offload-guide.md`.

## Verify the setup

```bash
claude mcp get playwright            # expect: Scope=User, Status=✔ Connected, Args include --browser msedge and --output-dir
which microsoft-edge                 # confirm system Edge exists (msedge needs this)
du -sh ~/.cache/ms-playwright/       # expect: very small (NO chromium-* directory)
git status --short | grep playwright # after using the browser in a repo: expect nothing
```

## Clean up (reclaim disk)

```bash
# Chromium browser pulled by mistake (~650M) — safe to remove if you use msedge:
rm -rf ~/.cache/ms-playwright/chromium-* ~/.cache/ms-playwright/chromium_headless_shell-* ~/.cache/ms-playwright/ffmpeg-*
# Redundant standalone npx 'playwright' entry (~19M) — @playwright/mcp already bundles playwright-core:
#   find it: for d in ~/.npm/_npx/*/; do grep -l '"playwright"' "$d/package.json" 2>/dev/null; done
# Leftover browser profile (e.g. tried chrome then switched to msedge) — regenerated on next run:
rm -rf ~/.cache/ms-playwright-mcp/mcp-chrome-*
```

Profiles pile up, one per directory a session ever opened the browser in. List them with their
size and whether a browser holds them right now:

```bash
cd ~/.cache/ms-playwright-mcp && for d in mcp-* offload-*; do
  [ -d "$d" ] || continue
  l=$(readlink "$d/SingletonLock" 2>/dev/null); p=${l##*-}
  s=free; [ -n "$p" ] && kill -0 "$p" 2>/dev/null && s=IN-USE
  printf '%-24s %6s  %s\n' "$d" "$(du -sh "$d" | cut -f1)" "$s"
done
```

A `free` profile can be deleted; it is regenerated on next use, **without its logins**. Never
delete an `IN-USE` one. Old files in the output directory are safe to delete at any time.
Do NOT delete the npx `@playwright/mcp` entry (that's the server — keep it).

## How to "self-check" a web page

- Page with **HTTP basic auth**: embed the credentials in the URL when navigating —
  `https://USER:PASS@host/...` (don't write credentials into a committed file; pull them from
  `.env`/a secret).
- Common tools: `browser_navigate` (open URL) → `browser_console_messages` (read console errors,
  filter `level: error`) → `browser_network_requests` (inspect 404/failed requests) → `browser_snapshot`
  (accessibility tree — better than a screenshot for the agent to read) → `browser_take_screenshot` (image).
- Sites with a normal/Let's Encrypt cert: `--ignore-https-errors` is already on, so certs aren't a blocker.
- Close the browser when done (`browser_close`): it frees the profile for another session in the
  same directory.

## Why `msedge` (not the default `chrome`)

`@playwright/mcp` defaults to `--browser chrome` → looks for Google Chrome at `/opt/google/chrome/chrome`.
If the machine has no Chrome, it errors and asks for `npx playwright install chrome` — which on Linux
**needs sudo** (installs system deps) → friction. This machine has **Edge** preinstalled, so
`--browser msedge` runs immediately, 0 downloads, 0 sudo. (The `EDOA/crm-edoa-client` repo also uses
exactly this approach in its own `.mcp.json`.)

## Scope: user vs project (.mcp.json)

- **User scope** (`-s user`, file `~/.claude.json`): once, every repo uses it. **Recommended** for a
  personal tool like Playwright. Not committed, private.
- **Project scope** (`.mcp.json` at the repo root): committed with the repo, shared with the team;
  project scope **overrides** user scope for that repo. Use it when the whole team should share a
  server (e.g. this repo's AWS MCP servers live there). A project-scope `playwright` entry needs its
  own `--output-dir` for the same reason as above. Write it as
  `"--output-dir", "${HOME}/.cache/ms-playwright-mcp/output"`, never with your own home path,
  because the file may be shared.
- If a repo already has its own `.mcp.json` (e.g. EDOA), it still works fine — no conflict with user scope.

Verified 2026-11-16 with `@playwright/mcp` 0.0.85: the profile name is
`mcp-<browser>-<sha256(working dir)[:7]>`; a second browser on a held profile fails with the message
above; with `--output-dir` in the user entry, a fresh session's navigation wrote its snapshot to
`~/.cache/ms-playwright-mcp/output` and nothing into the repo; `${HOME}` in an MCP config's `args`
reached the server expanded (Claude Code 2.1.325).
