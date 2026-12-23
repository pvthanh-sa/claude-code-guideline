---
name: secret-scan
description: 'Stage 6 of the DevOps pipeline. Tool-based secret scanning before pushing to GitHub. Bootstraps the guardrail (.gitleaks.toml + a pre-push hook + a GitHub Actions workflow) and runs an on-demand scan with Betterleaks (fallback Gitleaks). STOPS at human gate G6; never pushes or commits.'
disable-model-invocation: true
allowed-tools: Read, Glob, Grep, Bash, Write
argument-hint: '[--setup | --scan]'
---

# Secret Scan — Stage 6 (Pre-push secret gate)

The last gate before code leaves the machine. Scanning is done by a **tool** (Betterleaks,
falling back to Gitleaks) — not by Claude grepping. Two enforcement layers, per the DevSecOps
roadmap (defense-in-depth): a **local pre-push hook** (Layer 2) and a **CI workflow** (Layer 3).

> **Human gate G6:** This skill reports findings and **STOPS**. It never runs `git push` or
> `git commit`. You decide whether to push.

**Mode** from `$ARGUMENTS`:
- `--setup` → install the guardrail into this project (idempotent).
- `--scan` (default) → run a scan now. If the guardrail isn't installed, offer `--setup` first.

Resolve the template source (this skill is symlinked from the guideline repo, like `init-project`).
The templates are **not copied** into projects — they're read live from the guideline repo via the
symlink, so `readlink -f` is required to follow the symlink to the real path (and `$CLAUDE_SKILL_DIR`
may be the symlink path itself, or empty in some shells — handle both):
```bash
SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/secret-scan}" 2>/dev/null)"
GUIDELINE="$(dirname "$(dirname "$(dirname "$SK")")")"
TPL="$GUIDELINE/knowledge/templates/secret-scan"
test -d "$TPL" || { echo "ERROR: templates not found at $TPL — is the guideline repo present and the skill symlinked? (Guide §1.1)"; exit 1; }
# GUARD: secret-scan is meaningless outside a git repo, and --setup would otherwise create
# .githooks/ + .github/ files then fail on `git config core.hooksPath`. Check up front, both modes.
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "ERROR: not inside a git repository — cd into your project repo first (git init if new)."; exit 1; }
```

> The per-file installer below also verifies each template exists before copying — a template
> removed/renamed upstream surfaces as an error, not a silent "created" with no source.

---

## Setup mode (`--setup`)

Install the guardrail from the templates. Setup is **idempotent and drift-aware**: it creates
missing files, and for files that **already exist but differ from the current template** (e.g. an
older hook installed before a template fix) it reports the drift and refreshes them — guardrail files
are not user-customized, so keeping them in sync with the source is the point. It still asks before
overwriting a file the user has clearly hand-edited (a diff that isn't just the template moving
forward — when unsure, show the diff and ask).

```bash
mkdir -p .githooks .github/workflows
# install_or_refresh <template-file> <dest>: create if missing, refresh if it drifted from template.
install_or_refresh() {
  src="$1"; dst="$2"
  [ -f "$src" ] || { echo "ERROR: template missing: $src — guideline repo incomplete"; return 1; }
  if [ ! -f "$dst" ]; then cp "$src" "$dst"; echo "created  $dst";
  elif ! cmp -s "$src" "$dst"; then cp "$src" "$dst"; echo "refreshed $dst (was stale vs template)";
  else echo "ok       $dst (current)"; fi
}
install_or_refresh "$TPL/gitleaks.toml"   .gitleaks.toml
install_or_refresh "$TPL/pre-push"        .githooks/pre-push
install_or_refresh "$TPL/secret-scan.yml" .github/workflows/secret-scan.yml
chmod +x .githooks/pre-push
git config core.hooksPath .githooks
```

Then check a scanner is available (PATH binary **or** the Docker image, since the hook supports both)
and tell the user how to install one if not:
```bash
BL_IMG="ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3"   # same release as the hook and secret-scan.yml
# A betterleaks binary counts from 1.10.0 within v1 (GHSA-93cv-92xc-php5; v2 changes the CLI) — same rule as the hook.
bl_usable() { v=$(betterleaks version 2>/dev/null | head -n1 | sed 's/^v//'); case "$v" in 1.1[0-9]*|1.[2-9][0-9]*) return 0 ;; *) return 1 ;; esac; }
# A gitleaks binary counts from 8.25.0 within v8 (.gitleaks.toml uses [[allowlists]], which older gitleaks ignores) — same rule as the hook.
gl_usable() { v=$(gitleaks version 2>/dev/null | head -n1 | sed 's/^v//'); case "$v" in 8.2[5-9]*|8.[3-9][0-9]*) return 0 ;; *) return 1 ;; esac; }
command -v betterleaks >/dev/null 2>&1 && ! bl_usable && echo "WARN: betterleaks $(betterleaks version 2>/dev/null | head -n1) is skipped — upgrade to >= 1.10.0 ($TPL/README.md → Install)"
command -v gitleaks >/dev/null 2>&1 && ! gl_usable && echo "WARN: gitleaks $(gitleaks version 2>/dev/null | head -n1) is skipped — upgrade to >= 8.25.0 ($TPL/README.md → Install)"
if command -v betterleaks >/dev/null 2>&1 && bl_usable; then echo "scanner: betterleaks (binary)"
elif command -v gitleaks >/dev/null 2>&1 && gl_usable; then echo "scanner: gitleaks (binary)"
elif command -v docker >/dev/null 2>&1 && docker image inspect "$BL_IMG" >/dev/null 2>&1; then echo "scanner: betterleaks (docker)"
else echo "NOTE: no scanner — install one (options below, or see $TPL/README.md)"; fi
```

If **no scanner** is installed, present **both** options so the user picks (don't silently default to
gitleaks just because it has a one-line binary install). Betterleaks is preferred — by the original
Gitleaks author, MIT, drop-in (reads the same `.gitleaks.toml`):

```bash
# Betterleaks (preferred): brew install betterleaks   |   docker pull ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3
#                          sudo dnf install betterleaks (Fedora)   |   build from source (needs Go)
# Gitleaks (fallback, easiest on plain Linux): brew install gitleaks, or download the static
#   binary for the OS/arch from github.com/gitleaks/gitleaks/releases
```

> On plain Ubuntu/Debian (no Homebrew) the quickest path is Docker (`betterleaks` image) or the
> single gitleaks binary. Ask the user which they prefer; installing either is an outward network
> fetch, so confirm before running it.

After setup, run a scan (below). Note: `.gitleaks.toml`, `.githooks/`, and
`.github/workflows/secret-scan.yml` are tracked files (commit them whenever you choose — the user
manages git themselves).

## Scan mode (`--scan`, default)

Two checks, and they catch different things. **Run both.**

### 1. Tracked paths — the class a content scanner cannot see

```bash
git ls-files | grep -vE '(^|/)\.env\.example\.[^/]+$|\.(example|sample|template|dist)$' \
  | grep -nE '(^|/)(\.vault_pass(\.txt)?|\.env(\.[^/]+)?|\.mcp\.json|credentials\.json|id_(rsa|ed25519|ecdsa))$|(^|/)(group|host)_vars/[^/]+/vault(\.ya?ml)?$|(^|/)backend-[^/.]+\.hcl$|\.(pem|key|p12|pfx|tfstate|tfstate\.backup)$|(^|/)(tfplan[^/]*|[^/]*\.tfplan[^/]*)$' \
  && echo "❌ a credential FILE is tracked — see the hook's remediation order" || echo "✅ no credential file tracked"
```

Verified on a real Ansible project: `.vault_pass` holds the key that decrypts every vault in the
repo, and the scanner reads it and reports **no leaks found**. It is right to — a bare high-entropy
string with no keyword context matches no rule. The same is true of a raw token in `.mcp.json`. For
these files the only protection is `.gitignore`, which is one `git add -f` away from being bypassed
with no second opinion from the content scan. The pre-push hook runs this check *first*, and fails
closed.

### 2. Content

Pick the scanner (Betterleaks preferred). Use each tool's native invocation — betterleaks uses the
`git` subcommand, gitleaks uses `detect`. **Check whether the repo has any commits first:**

```bash
CFG=""; [ -f .gitleaks.toml ] && CFG="--config .gitleaks.toml"
BL_IMG="ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3"   # same release as the hook and secret-scan.yml
# A repo with no commits has no history to scan. `git .` / `detect` then examines ZERO BYTES
# and prints "no leaks found" -- a green gate that looked at nothing. Scan the tree instead.
set --
if git rev-parse --verify HEAD >/dev/null 2>&1; then MODE=git; else MODE=dir; echo "note: no commits yet — scanning the working tree"; fi
# Also read what a merge commit itself added: git log shows nothing for one. Only when this git knows the
# option (2.35) — gitleaks exits 0 when git refuses its arguments.
if [ "$MODE" = git ]; then
  if git log -1 --diff-merges=remerge >/dev/null 2>&1; then set -- "--log-opts=--full-history --diff-merges=remerge --all"
  else echo "WARN: git is older than 2.35 — what merge commits add is not scanned"; fi
fi
# A betterleaks binary counts from 1.10.0 within v1 (GHSA-93cv-92xc-php5; v2 changes the CLI) — same rule as the hook.
bl_usable() { v=$(betterleaks version 2>/dev/null | head -n1 | sed 's/^v//'); case "$v" in 1.1[0-9]*|1.[2-9][0-9]*) return 0 ;; *) return 1 ;; esac; }
# A gitleaks binary counts from 8.25.0 within v8 (.gitleaks.toml uses [[allowlists]], which older gitleaks ignores) — same rule as the hook.
gl_usable() { v=$(gitleaks version 2>/dev/null | head -n1 | sed 's/^v//'); case "$v" in 8.2[5-9]*|8.[3-9][0-9]*) return 0 ;; *) return 1 ;; esac; }
if command -v betterleaks >/dev/null 2>&1 && bl_usable; then
  betterleaks "$MODE" . --redact $CFG "$@"
elif command -v gitleaks >/dev/null 2>&1 && gl_usable; then
  if [ "$MODE" = git ]; then gitleaks detect --no-banner --redact $CFG "$@"; else gitleaks dir . --no-banner --redact $CFG; fi
elif command -v docker >/dev/null 2>&1 && docker image inspect "$BL_IMG" >/dev/null 2>&1; then
  # No PATH binary but the Docker image is pulled — run betterleaks through it.
  # -u matches host ownership (avoids git "dubious ownership"); repo mounted at /repo.
  docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/repo" -w /repo "$BL_IMG" "$MODE" . --redact $CFG "$@"
else
  echo "❌ no scanner — install a binary, or: docker pull $BL_IMG (see $TPL/README.md)"; exit 1
fi
```
> The pre-push hook uses this **same three-way detection** (binary → binary → Docker image) and the
> same no-commit fallback, so a Docker-only Betterleaks install drives both the on-demand scan and
> the local gate — no separate binary needed.
- Exit 0 → clean. Non-zero → potential secret(s) found (output is redacted).
- If findings appear, summarize: file, rule, and the remediation order (remove → **rotate** →
  ignore only if false positive via `.gitleaksignore`).

## Phase: STOP at Gate G6

```
## Secret scan (G6) — <repo>

Scanner: <betterleaks binary | gitleaks binary | betterleaks docker>   Guardrail: <installed | not installed>

Checks run: tracked-path guard ✅|❌ · content scan (<committed history | working tree>) ✅|❌

### Result: ✅ no secrets   |   ❌ N potential secret(s)
[if findings: list file · rule · (value redacted)]

---
👉 Next:
   - Clean: you may `git push` (the pre-push hook will re-scan as a backstop).
   - Findings: remove the secret, ROTATE it if real, re-run `/secret-scan`. Do NOT push yet.
   - Not set up? run `/secret-scan --setup` first.
(I do NOT push or commit.)
```

**Do not `git push` or `git commit`.** Wait for the human.

## Notes
- The local hook blocks `git push`; bypass is `git push --no-verify` (discourage — user owns the risk).
- Say **which target was scanned**, never just "clean". "History" and "working tree" answer different
  questions, and on a fresh repo the first one is vacuous.
- CI (`secret-scan.yml`) is the server-side backstop: on push/PR the full history of the commit under
  test, plus the credential-file path rule; weekly, every branch.
- Optional 3rd layer: GitHub native push protection (repo settings) — see `$TPL/README.md`.
- Complements the `security-auditor` agent (pattern grep) with a real, deterministic tool gate.
