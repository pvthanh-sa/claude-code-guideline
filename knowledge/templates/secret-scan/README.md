# Secret-scan setup (Stage 6)

Tool-based secret scanning before code reaches GitHub — **Betterleaks** preferred (drop-in for
Gitleaks; both read `.gitleaks.toml`), enforced at two layers (defense-in-depth):

- **Layer 2 — local pre-push hook** (`pre-push`): blocks `git push` on this machine if a secret is found.
- **Layer 3 — CI** (`secret-scan.yml`): on every push and PR, the full history of the commit under
  test; weekly (and on demand from the Actions tab) every branch. Any finding fails the run.

What each layer sees:

| Check | pre-push hook | CI |
|---|---|---|
| Secret **content** in history (rules + `db-uri-inline-password`) | ✓ | ✓ |
| A **credential file** committed — `.vault_pass`, `.env` and every `.env.<mode>` (`.env.local`, `.env.production`), `backend-<env>.hcl`, `.mcp.json`, `credentials.json`, `id_rsa`/`id_ed25519`/`id_ecdsa`, `*.pem`/`*.key`/`*.p12`/`*.pfx`, `group_vars`/`host_vars` `vault[.yml]`, `*.tfstate`, a saved plan (`tfplan*`, `*.tfplan*`) — even if deleted again; `.example`/`.sample`/`.template`/`.dist` twins are not matched | ✓ (files tracked at push time) | ✓ (every commit that added or changed one: rules `credential-file-committed` and `env-file-committed` for text; the *Binary credential files* step for binary ones, which the scanner skips) |
| A secret added by a **merge commit** itself (typed while resolving a conflict) | ✓ (git 2.35 or later) | ✓ |
| A leak on a branch other than the one being pushed | — | weekly scan |
| A key name in `deploy/ecs/<env>.secrets` (`DB_PASSWORD=db_password`, written by `/app-cicd`) | not reported — allowlisted for that path and a lowercase `snake_case` key only; a real value there is reported | same |

The CI scan of a push or PR reads only that commit's history on purpose: Betterleaks' default
(`git log --all`) would let one leak on a forgotten branch block every PR in the repo. The weekly
run is what still looks at every branch.

You can install this **automatically** with the `/secret-scan` skill, or **by hand** with the steps below.

## Manual install

```bash
# 1) Config (repo root)
cp gitleaks.toml /path/to/repo/.gitleaks.toml

# 2) Local pre-push hook — tracked in .githooks/ and shared via core.hooksPath
mkdir -p /path/to/repo/.githooks
cp pre-push /path/to/repo/.githooks/pre-push
chmod +x /path/to/repo/.githooks/pre-push
git -C /path/to/repo config core.hooksPath .githooks

# 3) CI workflow
mkdir -p /path/to/repo/.github/workflows
cp secret-scan.yml /path/to/repo/.github/workflows/secret-scan.yml
```

**A repo with no remote** never pushes, so `pre-push` never fires. It takes `pre-commit` instead, which
refuses a staged credential file by name, then scans what is being committed — `git commit -a` and
`git commit <path>` included — with the Docker image:

```bash
cp pre-commit /path/to/repo/.githooks/pre-commit && chmod +x /path/to/repo/.githooks/pre-commit
```

Either hook needs `core.hooksPath` set in **every clone**; git does not copy that setting.

## Install the scanner

**Betterleaks (preferred)** — by the original Gitleaks author, MIT, drop-in: reads `.gitleaks.toml`
+ `.gitleaksignore` unchanged. Pick whichever fits your OS:

```bash
brew install betterleaks                              # macOS / Linuxbrew
docker pull ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3    # any Docker host
sudo dnf install betterleaks                          # Fedora
# from source (needs Go): git clone https://github.com/betterleaks/betterleaks && cd betterleaks && make build
```

**Gitleaks (fallback)** — single static binary, easiest on plain Linux without brew/docker:

```bash
brew install gitleaks                                 # macOS / Linuxbrew
# or download the binary for your OS/arch from github.com/gitleaks/gitleaks/releases
```

**A gitleaks binary counts only from 8.25.0.** `.gitleaks.toml` uses the `[[allowlists]]` form, and
older gitleaks ignores it without an error — 8.24.3 then reports every allowlisted file as a leak and
blocks the push. The hook skips an older gitleaks with a warning, and the Docker image runs instead.

The pre-push hook and `/secret-scan` use a **three-way detection**: a `betterleaks` binary on PATH,
then a `gitleaks` binary, then **Betterleaks via the Docker image** (`docker image inspect` succeeds).
So `docker pull` alone is enough — no binary on PATH required for the local gate to work.

**A betterleaks binary counts only from 1.10.0, within v1.** Earlier releases run repo-local git
textconv helpers while scanning — code execution, GHSA-93cv-92xc-php5, fixed in 1.10.0 — and v2
changes the CLI the hook calls. The hook skips any other version with a warning naming it, and the
next scanner runs. Check yours with `betterleaks version`; upgrade with the package manager you
installed it with, or replace a downloaded binary (`~/.local/bin/betterleaks`) with the release asset
for your OS/arch after checking it against the release's `checksums.txt`. CI runs the
Betterleaks image pinned to a v1 release **by digest** (see `secret-scan.yml`): upstream's `:latest`
lags the newest v1 and is the tag that will jump to v2, whose CLI and config change.

## Run a scan manually

```bash
betterleaks git . --redact --config .gitleaks.toml             # native betterleaks (scans git history)
gitleaks detect --no-banner --redact --config .gitleaks.toml   # gitleaks (betterleaks also accepts this for compat)
# Docker-only (no binary): -u matches host ownership so git won't reject the mounted repo
docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/repo" -w /repo \
  ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3 git . --redact --config .gitleaks.toml
```

## Optional Layer — GitHub push protection (native)

For an extra server-side gate, enable GitHub's native secret scanning + **push protection** in
repo settings → *Code security and analysis* (free for public repos; GitHub Advanced Security for
private/org). It rejects pushes containing recognised secret patterns.

## Notes

- **A front end that commits `.env.production`** (Vite and Next.js allow it for public values) is
  blocked on purpose: nothing in the file's name says its values are public. With `/app-cicd` that
  configuration lives in `deploy/static/<env>.env`, where the build accepts only names with a public
  prefix. To keep the file anyway, add that one path to the `[[rules.allowlists]]` of
  `env-file-committed` in `.gitleaks.toml` and to the twins line of the hook, with the reason.
- **A binary credential file kept on purpose** (a test keystore): CI prints one line per commit and file;
  put it in `.gitleaksignore`. The pre-commit hook takes the same line without the commit
  (`test/fixtures/dev.p12:credential-file-committed:0`).

- Bypass the local hook only when you're certain it's a false positive: `git push --no-verify`.
- Real leak? **Rotate the credential immediately** — removing it from code is not enough.
- Persistent false positive? Add its fingerprint to `.gitleaksignore` (one per line).
