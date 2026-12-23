# `/app-cicd` first trial — 35 findings, verified and fixed — 2026-12-22

The first run of `/app-cicd` on a real project: a Nuxt static client and a Node.js Lambda backend, both
without a GitHub remote. The trial reported 35 findings (F1–F35). Each one was reproduced before
anything was changed; the ones that hold are fixed in the kit, and one does not hold.

**Result: 34 hold and are fixed · 1 does not hold (F29) · 2 of the report's own statements corrected
(F15, F16) · 5 more defects found while re-checking (N1–N5).**

What this proves and what it does not: every script and workflow step below was run on this machine —
against fixtures, clones of the trial's repos, a fake S3 endpoint, a stub `gh`, and the real AWS CLI's
own argument validation. **No workflow has run on GitHub Actions and nothing was deployed to AWS.** The
first pull request and the first deploy to a non-production environment are still the real test.

## The two that mattered most

| | What was wrong | Now |
|---|---|---|
| **F4** | zizmor skips a workflow it cannot parse, prints "No findings", exits 0. `verify.sh` and App CI both reported PASS on a file nobody had audited. Reproduced with one good and one broken workflow | `--strict-collection` in `verify.sh`, `strict-collection: true` in `app-ci.yml`: the same pair now exits 1 |
| **F16** | Repos created, renamed or transferred after 2026-07-15 issue `repo:<org>@<org-id>/<repo>@<repo-id>:…`. A role trusting the classic form cannot be assumed by them | Every document says to **read** the prefix (`…/actions/oidc/customization/sub`), never derive it; the spec has a column for it; the library's OIDC module accepts both forms |

## Every finding

| # | Holds | Change |
|---|---|---|
| F1 | yes | `NO_CACHE_PATHS` in `app-cd-static.yml`: a file inside the immutable directory that keeps its name (`_nuxt/builds/latest.json`) is no longer cached for a year |
| F2 | yes | A warning when most scripts have no recognisable hash. The pattern was not widened: a hash-only name and `module01.js` look the same, and guessing wrong caches a mutable file for a year |
| F3 | yes | `--repo ""` (outside a work tree) exits 2 "could not run", not 1 "the workflow is wrong" |
| F4 | yes | above |
| F5 | yes | The Grype baseline reads the devDependencies switch from `app-ci.yml`, so it counts what CI counts |
| F6 | yes | Betterleaks over the whole history is part of the baseline |
| F7 | yes | `hint_lambda` in `preflight.sh`; Lambda is decided before "no Dockerfile → static" |
| F8 | yes | New target `lambda` and `app-cd-lambda.yml` (below); `--ci-only` works without a Dockerfile |
| F9 | yes | `app-cicd:pre-upload` / `post-upload` blocks and per-file metadata |
| F10 | yes | `SMOKE_EXPECT_STATUS` + `SMOKE_BASIC_AUTH`: a gated site is tested through its gate. 8 cases, including "the gate is open by accident" |
| F11 | yes | Production-only path documented; all templates fitted that way pass actionlint and zizmor |
| F12 | yes | Nuxt row (`nuxt generate`), and where a build variable set in a script or config goes |
| F13 | yes | Lockfiles from `git ls-files`; `dependabot.yml` uses `directories:` |
| F14 | yes | `--local`: no workflows, the same scanners become the gate, plus a pre-commit hook |
| F15 | yes | Free + private fallback documented. **Corrected:** the report suggests trusting `ref:refs/tags/v*`; the module refuses wildcards on purpose, so that is not offered |
| F16 | yes | above. **Corrected:** the report says the module does not block the new form; its precondition did reject it |
| F17 | yes | The outputs table says "or its equivalent" for projects that do not use the house modules |
| F18 | yes | Warning: IAM for CloudFront KeyValueStore is per store, not per key — routes and a gate's secret must not share a store the pipeline can write |
| F19 | yes | *Finding the runtime version* in `build-snippets.md` |
| F20 | yes | `app-cicd:container` markers |
| F21 | yes | What to write when the GitHub plan cannot be read |
| F22 | yes | *Delegated runs* section |
| F23 | yes | *Tests that need a service*: wait for an answer, not for an open port |
| F24 | yes | The baseline reads HEAD **plus** the uncommitted files — what the pull request will contain |
| F25, F26 | yes | Currency evidence reused per target per day; one combined incident search |
| F27 | yes | hadolint SKIP says "no Dockerfile" |
| F28 | yes | The Lambda build checks native modules against the function's architecture |
| **F29** | **no** | AWS CLI v2 (2.32.7) sends `text/javascript` for `.mjs`, measured against a fake S3 endpoint. No change |
| F30 | yes | A unique image tag per run, removed on exit |
| F31 | yes | The offline note names a token with no permission at all |
| F32 | yes | *Project gates* and *Steps added to the templates* in the decisions record |
| F33 | yes | The production check runs from the tagged commit, so it stops mistakes, not a person who edits it. Two settings stop that — who may create `v*`, and an environment admitting only `v*` — and they are now required **before** the production role is applied |
| F34 | yes | Only the newest **push** run on the release branch counts, not a pull request's run. 8 cases with a stub `gh`; the query checked against the real API |
| F35 | yes | `*.key` and committed `.env.<env>` files are caught; `.example`/`.sample`/`.template`/`.dist` twins are not. Betterleaks, gitleaks 8.25.0 and 8.30.1, the hook and the skill's one-liner agree on 11 paths |

## New: the Lambda target

`setup` (identical in all four CD templates) → `build` with no credentials (one zip; size, architecture
and secret checks) → `deploy` running only the AWS CLI: code uploaded by hash → version published →
**that version invoked** → alias moved. With an alias a failing version never gets traffic, and rollback
is moving the alias back. Without one the callers run `$LATEST`: new code is live at upload.
Simulated: 6 packaging and 11 deploy cases.

## Found while re-checking

| # | Severity | What | Change |
|---|---|---|---|
| **N1** | high | `tool-currency.py` read only GitHub's advisory **database** for an action. A maintainer's advisory reaches it days or weeks later: `GHSA-r4rr-x8p7-qv2x` (codeql-action) and `GHSA-3p87-cmgv-85j2` (claude-code-action), both HIGH, returned 404 there while the script said "none affect this version" | Reads the repo's own advisories as well |
| **N2** | medium | Its range parser read `>= v0.69.0 && < v0.70.0` as `>= v0.69.0`, a false alarm on every newer Syft; it also ignored `and` / `or` | Rewritten; a range it cannot read is reported for a person to read. 19 cases + every advisory of 12 repos |
| **N3** | high | `claude-code-action` v1.0.258 in the PR-review kit is affected by `GHSA-3p87-cmgv-85j2` (untrusted PR content can run commands or reach credentials) | v1.0.298. That release changes tag mode's default permission mode to `auto`; both workflows set `acceptEdits` explicitly, as before. The kit's arguments were run through the action's own parser |
| **N4** | low | `codeql-action` v4.39.4 in App CI and `iac-scan.yml` is in the range of `GHSA-r4rr-x8p7-qv2x`. The kit uses only `upload-sarif`; the leak is in `init` with registry credentials, so nothing was exposed | v4.39.7 |
| **N5** | medium | The baseline's Trivy scan filtered secrets by severity too, so a Slack webhook in an image layer passed `--local`, where that scan is the gate. CI was right: it scans secrets unfiltered | Any secret counts, as in CI. The same image: PASS before, FAIL now |

`sbom-action` in the ECS and GitOps templates also let the action choose its Syft version; it is pinned now.

## Checks on the final state

actionlint 1.7.12 and zizmor 1.33.1 (strict) clean on every app, IaC and secret-scan workflow ·
shellcheck clean on the skill's scripts · `verify.sh` end to end: Lambda fixture PASS, static fixture
PASS, broken workflow FAIL (1), empty `--repo` 2 · `tool-currency.py --fail-on-risk` on every kit path:
no pin at risk · OIDC module: 12 of 12 `terraform test` cases (one of them failed before the fix).

## Left as it is, on purpose

- **"Newer" pins are not bumped.** `tool-currency.py` lists them; none is at risk, and `/app-cicd` weighs
  them when it installs. Betterleaks 2.0 and Grype 0.124 are less than a week old.
- **Example credentials in `.claude/skills/**` references** (19) are flagged by Betterleaks in a project
  that *copies* the skills instead of linking them. They are examples; that project lists them in its
  `.gitleaksignore`.

## Second run, 2026-12-23 — the fixed kit with `--local`

The same two repos, on kit `c1e464f`. Of F1–F35 none came back. It reported 10 new findings (numbered T1–T10
here; the trial calls them N1–N10), and checking them turned up two more (T11, T12). The trial then found T13 in the fix for F35,
and a review of the commit led to T14.

| # | Holds | Change |
|---|---|---|
| **T11** | **high** | The pre-commit hook let secrets through on `git commit -a` and `git commit <path>`: git commits those from a temporary index, the container read the old one, "scanned 0 bytes", exit 0. The hook now passes `GIT_INDEX_FILE`; it also works in a linked worktree |
| **T13** | **high** | `env-file-committed` took the file's whole content as the secret, so any global allowlist excused the file: a `.env.production` holding `<your-api-key>`, or just `DEBUG=false` (a built-in allowlist), passed every layer that scans content. The secret is now the first `=` or `:`. Of 14 kinds of content the old rule missed 6, the new one misses 1 (a bare token, not a dotenv file). The one-character regex the trial proposed was worse: the built-in lists excuse a single letter |
| **T14** | **high** | Binary credential files (`*.p12`, a DER `*.key`, `*.tfstate`, a saved plan) passed the pre-commit hook, `verify.sh` **and CI**: git shows no diff for a binary file, so the scanner reads nothing and says clean, while the docs said CI caught them. The hook now has the path guard `pre-push` had; `secret-scan.yml` and `verify.sh` match binary files by name over the history. A deliberate one goes in `.gitleaksignore`. Found by the automated review of `3eb743f` (the hook) and by checking the other layers (CI) |
| **T15** | medium | `git log` shows nothing for a merge commit, so a secret or a key file added while resolving a conflict passed the scanner in every layer that reads history. All of them now use `--diff-merges=remerge`: what the merge itself added, no duplicates. Also, `server.example.key` counted as a harmless twin; only `.env.example.<x>` may have a suffix after `.example` now. Found by the automated review of `1fcec93` |
| **T12** | medium | An ignored file staged with `git add -f .env` was missing from what `verify.sh` scans. It is scanned now |
| T1 | yes | `git rm`-ed files and the old names of `git mv` were still scanned. The clone is now filled from the real tree |
| T2 | yes | The hook is a kit file, `secret-scan/pre-commit`: image by digest, no network. `pre-push` too. `tool-currency.py` and *Kit currency* read both hooks and `verify.sh` |
| T3 | yes | `--local` says which pins to check and has its own G3c report |
| T4 | yes | Whether devDependencies count is committed in `.syft.yaml`; with no choice recorded `--local` counts them and says so (fe: 710 packages, 700 without) |
| T5 | yes | Every scanner lists what it found (first 20), secrets in a stable order |
| T6 | yes | `verify.sh --local` warns when no pre-commit hook is active, or it is not the kit's |
| T7 | yes | Lambda without an alias: invoke `$LATEST` first, publish only what passed |
| T8 | yes | Lambda without an alias: the summary names the previous version and prints commands that restore its code, checked by hash. Needs `lambda:ListVersionsByFunction` |
| T9 | in part | `SMOKE_URL` + `SMOKE_EXPECT_STATUS` for the public path. No check of the response body: a direct invoke is answered by the function itself, so a 401 cannot come from elsewhere |
| T10 | in part | Documented, no `force` input: production never deploys from a manual run. A `CONFIG_REVISION` variable in Terraform starts fresh instances |

Checked here: `env-file-committed` on Betterleaks 1.10.1 and gitleaks 8.30.1 (staged, history, directory) and
8.25.0 (history), no `.example`-style twin flagged · the path guards on 21 files (hook) and 5 histories (CI step) · the hook in 7 commits (3 kinds of commit, worktrees, clean ones) · the Lambda deploy steps in 9
cases against a stub AWS CLI · `verify.sh --local` on clones of both repos and a fixture · actionlint, zizmor
(the Lambda template), shellcheck · no pin at risk. Still nothing has run on GitHub Actions or AWS.
