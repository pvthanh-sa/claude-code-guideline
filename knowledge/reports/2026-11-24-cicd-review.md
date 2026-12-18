# CI/CD review — infra gates + backend (ECS) + front end (static) + workflow docs — 2026-11-24

Three review rounds, seven agents, every high-impact claim re-checked against upstream source or a
fixture. No template, skill or doc was changed by the review — this file is the only output.

| Round | Agents | Purpose |
|---|---|---|
| 1 | infra CI/CD · app CI/CD (ECS backend) · docs integration | independent first read, each with its own scope |
| 2 | adversarial verifier (9 claims) · gap hunter (static front end + backend day-2) | try to refute round 1; find what it missed |
| 3 | adversarial verifier (round-2 claims) + steelman + priority critique | try to refute round 2; decide what to keep; order the fixes |

Plus direct checks: zizmor-action lock files at the pinned SHA, trivy-action / setup-trivy cache
inputs at the pinned SHAs, `github/docs` gated-features note for environments, `github/docs` OIDC
reference (`ACTIONS_ID_TOKEN_REQUEST_*` in every step's environment).

Confidence labels: **V** = verified (ran a fixture or read upstream source at the pinned SHA),
**L** = likely (reasoned from code/docs, not executed).

---

## Verdict: is it effective as shipped? **Direction yes — as shipped, not yet.**

| Area | Design | As shipped |
|---|---|---|
| App CD core (ECS) — trigger model, one release job, reuse-or-build, scan-before-push, digest deploy | strong | works mechanically, but blocked by A1/A2/A3 |
| App CI | strong | first PR is red (A1) |
| Front end (static) CD | adequate | breaks open tabs on every deploy, can wipe the site green, build code sits beside the prod OIDC token |
| Infra CI (iac-scan / ansible-scan / secret-scan) | sound (no `paths:`, two scanners) | runs **after** apply; only blocking scanner is tfvars-blind; lower supply-chain bar than the app kit |
| Integration into `devops-workflow.md` / `pipeline-usage-guide.md` | consistent (links, anchors, counts all resolve) | models 3c as a side branch; real flow loops back to infra; no gate reviews the installed pipelines; prod-approval guarantee depends on the GitHub plan |

---

## A — App kit, must fix before the first real use (P0)

**A1 · high · V — `app-ci.yml:256-258` — `workflow-lint` is red on every PR.**
zizmor-action `v0.9.0` (`bd12b49…`) ships locks up to `zizmor-1.33.0.txt`; `action.sh:82-84` dies with
"Unknown version 1.33.1; was it released after this action?". zizmor 1.33.1 was published 5 h after
the action release; its lock exists only on unreleased `main`. `verify.sh` runs the 1.33.1 *image*,
so G3c reports PASS while CI is red. `tool-currency.py` does not read `with: version:`.
→ `version: 1.33.0` + matching `IMG_ZIZMOR` digest; teach `tool-currency.py` to read `with: version:`
and to flag a release younger than the Dependabot cooldown.

**A2 · high · V — `app-cd-ecs.yml:197-216` (same in gitops) — the release job runs a cached Trivy binary with production credentials.**
trivy-action `ed142fd` `cache` defaults to `'true'` → setup-trivy `3fb12ec` restores the binary from
`trivy-binary-v0.70.0-Linux-X64` and the DB from `cache-trivy-*`; App CI's `container` job writes
those keys on pushes to main/develop, and tag runs restore from the default branch. Code execution in
any default-branch run (a compromised dependency in `build-test`) can poison the entry (Cacheract);
the next `v*` release then executes it after `configure-aws-credentials`. zizmor does not flag it.
Contradicts README "No layer or dependency cache in release builds".
→ `cache: false` on every trivy-action step in `app-cd-*.yml`.

**A3 · high · V — README:181-184, `app-cd-ecs.yml:260-268` vs house `ecs` module — runtime config/secrets have no owner.**
The kit says Terraform owns env/secrets and they "ride along"; `modules/ecs/container_definitions/server-task-def.json.tpl:18-19`
hard-codes `"environment": [], "secrets": []`, the module has no such input, and its README says the
wiring is "set in CI/CD's taskdef.json at deploy time". `.claude/skills/terraform-engineer/references/module-inventory.md:106`
lists `environment_variables`/`secrets` inputs that do not exist. First deploy of any app needing
config starts with none; a later Terraform re-registration silently drops hand-added env.
→ Decide ownership: CI renders per-environment secret **ARNs** (never values) through
render-task-definition's `environment-variables`/`secrets` inputs from a committed overlay; fix the
inventory and the module README contradiction.

**A4 · high · V — the deploy contract arrives after the permissive role is already applied.**
`/iac-implement` and `infra-spec-template.md` never set `subject_claims` / `attach_default_permissions_policy`.
Module defaults: `repo:<org>/<repo>:*` and a default policy on `Resource: "*"` that includes
`s3:GetObject/PutObject/DeleteObject` — any branch with push access may reach the Terraform state
bucket unless a bucket policy blocks it. The reference env (`scheduled_ecs_task_sample/main.tf:210-225`)
and `terraform-engineer/references/security-patterns.md` teach the same `:*`. The narrowing is only
printed at G3c, so every app onboarding is a second plan/apply.
→ `/iac-implement` emits one role per environment narrowed to `:environment:<env>`, default policy
off, the scoped policy (CodeDeploy to `application:<app>` / `deploymentgroup:<app>/<dg>`,
`ecs:TagResource` with `ecs:CreateAction=RegisterTaskDefinition`, `ecs:RunTask`/`DescribeTasks` if
migrations, `s3:PutObject` on the revisions key if rotation). Fix the reference patterns.
**Check already-applied environments built on the defaults.**

**A5 · high · V — the production approval gate is plan-dependent and the tag is unchecked.**
`github/docs` `data/reusables/gated-features/environments.md`: on Free/Pro/Team, required reviewers
(and wait timers) are only available for **public** repositories; on Free, private repos get no
environments or environment secrets at all. README:121/256 and the guide FAQ promise "production
waits for the Required reviewers". `setup` maps `push:refs/tags/v*` → production with no check that
the commit is on `main` or passed App CI; `v*` also matches `vendor-fix`.
→ State the plan requirement next to every "Required reviewers"; G3c checks
`gh api repos/$REPO/environments/production --jq .protection_rules`; in `setup`:
`git merge-base --is-ancestor "$GITHUB_SHA" origin/main` + required check-runs green (widen
`setup` permissions to `contents`/`checks: read`); tag pattern `v[0-9]+.[0-9]+.[0-9]+*`; tag ruleset mandatory.

**A6 · high (correctness) · L — `app-cd-ecs.yml:160-170` — reuse trusts a 7-char tag.**
Two legitimately built commits sharing a 7-hex prefix (~0.7 % at 2 000 images) → the later deploy
silently ships the earlier image; IMMUTABLE would have rejected the push, the reuse path accepts it.
→ Full-SHA tags + assert `org.opencontainers.image.revision` on reuse (needs the `${GITHUB_SHA::7}`
line in `rules/cicd.md` changed; the ecs module text already says "full-SHA tags").

**A7 · conditional high · V — `rds_rotation_rollout` breaks wherever it is deployed.**
Its default, "Recommended" mode `codedeploy_s3_appspec` expects CI to publish a stable appspec key
(README:86); the kit never does, so the handler falls back to `appspec.yaml` written by
`codedeploy/main.tf:174-183` with the bootstrap task definition whose image is never pushed →
CannotPullContainerError on the first rotation. `codedeploy/main.tf:135-146` also expires all objects
after 90 days.
→ After a successful deploy, publish the rendered appspec to the stable key (+ IAM).

### Front end (static) — P0 for any SPA

**F1 · high (UX) · V — `app-cd-static.yml:149-150` — every deploy breaks open tabs.** `sync --delete`
removes the previous chunks right after invalidation; `s3_frontend` maps 403/404 → `/index.html` 200
(`spa_mode` default true) with TTL 0, so a lazy route in an open tab receives HTML → "Failed to fetch
dynamically imported module". → Lagged prune (delete only assets neither the current nor the previous
manifest references); `spa_mode=false` and let the CloudFront Function route, so a missing chunk is an
honest 404 the app can reload on.

**F2 · high · V — `:129,150` — a green run can wipe the site.** Only `test -d`; an empty or relocated
output (`dist/<p>/browser`, `dist/client`) deletes root `index.html` and every asset. No smoke test.
→ Assert `$BUILD_DIR/index.html` + a minimum file count; after deploy fetch index + every `<script src>`
expecting 200/JS. (Versioning is already on in the module — recovery is possible for 30 days; README:306 is stale.)

**F3 · medium-high · V — `:73-75,110-116` — dependency code runs beside the production OIDC token.**
With `id-token: write`, `ACTIONS_ID_TOKEN_REQUEST_URL/TOKEN` are in every `run:` step's environment
(`github/docs` OIDC reference; runner `ScriptHandler.cs`). A postinstall script can mint a
`…:environment:production` token and assume the deploy role from elsewhere. (A compromised build can
already ship malicious JS; the token adds bucket write/delete beyond the job.)
→ Split: `build` job without id-token (`--ignore-scripts` where possible, artifact + sha256) →
`deploy` job with environment + id-token running only the AWS CLI. Document it as the exception to
the one-job rule; public build config from repo-level variables or committed `.env.<env>`.

**F4 · medium · V — Syft drops JavaScript devDependencies by default** (sbom-action v0.24.3 → syft
v1.54.0, `IncludeDevDependencies` false). For SPAs the bundled libraries are often devDependencies, so
the only SCA is blind. → `SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES=true`; scan `dist` for secrets/`.map`.

**F5 · medium · V/L — rollback is a rebuild** (floating `node-version: '22'`, current `vars.*`,
re-approval, then the prune again). → Immutable releases (`releases/<sha>/` or a retained artifact)
and a restore input that re-syncs without building.

**F6 · medium · V/L — "hashed" is decided by directory name**; root-level hashed files (workbox) go up
with `index.html`; `public/assets/*` (unhashed) get `immutable, max-age=1y`.

---

## B — Infra CI/CD

**B1 · high · V — the infra gate runs after the change is live.** Documented flow: G3 →
"you run `terraform apply tfplan`" → … → G6 `git push` (`devops-workflow.md:35,58`; guide `:1310`).
Locally `trivy config . … || true`, and a missing tool prints "SKIPPED locally (the CI iac-scan gate
still runs it on PR)" (`iac-implement/SKILL.md:258-262`). Nothing ties the applied tree to a merged commit.
→ Local HIGH/CRITICAL is a hard stop at G3 (install-or-fail, like the Ansible gate); apply only from
merged `main` (clean tree, `HEAD == origin/main`); for prod, plan-on-PR with a read-only OIDC role
(state may hold secrets — scope its KMS); nightly `plan -detailed-exitcode` for drift. Write the
"why infra has no CD" decision down (the old "kept separate so you stay in control" line was removed).

**B2 · high · V — `iac-scan.yml:128-139` — the only blocking scanner never sees `terraform.tfvars`.**
Fixture: `ssh_cidrs = ["0.0.0.0/0"]` in `environments/prod/terraform.tfvars` → trivy 0.70.0 exit 0
("Variable values were not found"); `*.auto.tfvars` not loaded either. A **global** `--tf-vars a,b` is
wrong (merged into every root, last wins → false negatives). Per root works through module calls:
`trivy config --tf-vars "$d/terraform.tfvars" "$d"` → AWS-0107 HIGH, exit 1.
→ Loop over the roots the validate step already finds.

**B3 · medium · V — `iac-scan.yml:133-139,146-160` — on a private repo a Trivy failure prints no reason**
(SARIF-only output, upload skipped); and "enable Code Security and these resume" is false — the
condition is `!github.event.repository.private`. → Blocking pass with `format: table`, separate
`exit-code: 0` SARIF pass (as `app-ci.yml` does); gate uploads on a repo variable.

**B4 · medium · V — secret scan.** (a) CI cannot see credential files with random content
(`.vault_pass`, `backend-*.hcl`) — only the per-clone `pre-push` guard does, and it reads the index,
not the pushed history. Verified fix: a path rule in `gitleaks.toml`
(`(^|/)(\.vault_pass(\.txt)?|backend-[^/]+\.hcl|\.mcp\.json|credentials\.json|id_(rsa|ed25519|ecdsa))$`).
(b) `fetch-depth: 0` fetches every branch and betterleaks defaults to `log --all`, so one leak on any
branch blocks every PR → `--log-opts="--full-history --diff-filter=tuxdb HEAD"` on PRs + a scheduled
`--all` scan. (c) the hook uses any `betterleaks` on PATH — on this workstation `~/.local/bin/betterleaks`
is **1.4.1**, inside GHSA-93cv-92xc-php5 (< 1.10.0); require ≥ 1.10.0 or fall back to the image.

**B5 · medium · V — supply-chain bar below the app kit.** zizmor: 8 × `unpinned-uses` (checkout@v6,
setup-terraform@v4, setup-tflint@v6, upload-sarif@v4; ansible: checkout@v4, setup-python@v5), no
`persist-credentials: false`, workflow-level `security-events: write`, `pip install checkov`
unpinned, terraform/tflint `latest`, no Dependabot for infra repos. Mitigating: iac-scan holds no AWS
credentials, and `trivy-action@v0.36.0` is an immutable release (tag ≈ SHA). → Bring both scan
templates to the app-kit bar; run `tool-currency.py` over them.

**B6 · medium · V — `ansible/scan.yml:140-163` targeting guard** misses `hosts: '*'`, the list form,
`ansible_ssh_extra_args: '-o StrictHostKeyChecking=no'`, `UserKnownHostsFile=/dev/null`.

**B7 · medium · L — `.trivyignore` is repo-wide and never expires** (a lab suppression silences prod;
`rules/cicd.md` requires reason + expiry) → `.trivyignore.yaml` with `paths:` + `expired_at:`.

**B8 · low** — `tflint --init || true` without `GITHUB_TOKEN`/`--recursive`; no `timeout-minutes`;
`secret-scan.yml` has no concurrency; stale "path-filtered" wording in `ansible/README.md:17`,
`iac-scan/README.md:95-101`, guide `:696,708-709`; README tells you to require "`iac-scan`" but the
check is named `fmt / validate / lint / misconfig`.

---

## C — Backend day-2 (P1)

| ID | Sev | Finding | Fix |
|---|---|---|---|
| C1 | high (shared account) / low (account per env) · V | CodeDeploy actions on `"*"`: a develop job can CreateDeployment into another app's/env's deployment group with any existing task-def ARN (PassRole does not stop it — CodeDeploy uses its own service role) | scope as in A4 |
| C2 | medium · V | no migration step; appspec has no hooks. The pinned deploy action's `run-task` blocks the deploy only with `wait-for-task-stopped: true`, and needs subnets/SGs + a command override + `ecs:RunTask/DescribeTasks` | run-task step + **expand/contract** rule (neither in-boot nor run-task migrations survive a CodeDeploy rollback) |
| C3 | medium · V | 1 h OIDC session vs build + scan + wait; the bundled CodeDeploy waiter swallows `ExpiredToken` and retries → a succeeded deploy is reported failed and the rollback printed. Low with module defaults (AllAtOnce, 1-min termination) | re-run `configure-aws-credentials` just before the deploy |
| C4 | medium · V | "restores a known state" is false for config: secrets resolve to the current version; `stop-deployment` works only inside the 1-minute termination window | say rollback restores image + task def only; additive secret changes |
| C5 | medium · V | no test-traffic hook, no alarm-based rollback, no failure notification, no deploy marker | smoke test via test listener; alarms; SNS → `chatbot_slack`; `if: failure()` notify |
| C6 | medium · V | no hotfix path (staging policy admits only `staging`; no back-merge; whole-tree Grype/Trivy can block a hotfix with no break-glass) | document release model; `hotfix/*` policy; time-boxed owner-approved ignore |
| C7 | medium · V | two CD workflows share `deploy-<env>`: a newer pending run cancels the other workflow's pending run — a deploy silently dropped | `deploy-${{ github.workflow }}-<env>` or `queue: max` |
| C8 | medium · V | hadolint at `error` passes `FROM node:latest` / `USER root` / no HEALTHCHECK (rc 0) | `override: error: [DL3002, DL3006, DL3007, DL3057]` |
| C9 | low · V | `verify.sh`: SKIP hadolint when the Dockerfile is not at root yet PASS; any local binary version; baseline Grype ignores `.grype.yaml`; Trivy baseline only with a local binary | align with CI |
| C10 | low · L | `platforms: linux/amd64` hard-coded vs the module's `cpu_architecture = "ARM64"` | read `runtimePlatform` or fail fast |
| C11 | low · V | rollback summary prints the in-progress and completed commands in one block; "run with the deploy role" — humans cannot assume it | two blocks; name an operator role |
| C12 | low · V | no CODEOWNERS / approval on `.github/workflows/**` (Dependabot action bumps; zizmor online audits partly mitigate) | CODEOWNERS + 1 review |

---

## D — Integration into `devops-workflow.md` / `pipeline-usage-guide.md`

**D1 · high · V — 3c is drawn as a side branch; the real path is a loop.** The deploy contract is known
only at G3c (A4), so onboarding = G3 apply → G3c → back to the infra repo → `/iac-implement` → G3
plan/apply (→ G4 again?) → `gh` wiring. The map shows none of it; the guide compresses it into "fix any
missing infra via `/iac-implement`". → Capture app repos, targets and branch → env at G1; draw the
3c → 3 → 4 arrow.

**D2 · medium · V — no gate reviews the installed app pipelines.** `/infra-review` aborts on an app repo
("contains neither Terraform nor Ansible"); app repos go G3c → G6; `infrastructure.md` does not record
app repo → OIDC role → GitHub Environment. → Say G3c *is* the app review and recommend
`/claude-review-setup` in every app repo; add a "Delivery" table to `infrastructure.md`.

**D3 · medium · V — the infra "no CD, human applies" decision is not written down** (B1), nor the team
rules that make it safe.

**D4 · medium · V — the Terraform → GitHub hand-off is not executable from the runbook.** Needs state
access per account *and* GitHub admin on the app repo (often two people); `CONTAINER_NAME` and
`CODEDEPLOY_*` come from module *inputs*; no procedure for a renamed output, a new environment, or a
lab teardown/re-apply. → One non-sensitive `app_deploy_contract` output per app per env + a printed
`terraform output -json | jq | gh variable set` loop; a "changing the contract" subsection.

**D5 · medium · V — lifecycle missing.** `--upgrade` appears only in SKILL.md; the FAQ says "run it once";
the re-evaluation date has no owner or trigger; the guideline repo has no Dependabot, so kit pins rot
while each app repo's Dependabot moves ahead (an upgrade could downgrade a pin). → "When to run
`/app-cicd`" table; owner field in the decisions template; never-downgrade rule; scheduled
`tool-currency.py` on the guideline repo.

**D6 · medium · L — the app-repo session has neither the rules nor the deny-list the docs imply**
(no `/init-project` there; SKILL cites bare `rules/cicd.md`; `allowed-tools: Bash` unscoped).
→ Read `$GUIDELINE/.claude/rules/cicd.md` explicitly in Phase 0; state whether app repos get `/init-project`.

**D7 · low · V** — guide session guidance says "Stages 3 → 4 → 5 → 6 all run in that one session" /
new sessions "only twice" without the 3c exception (`devops-workflow.md:67-68` has it); SKILL's
"You run next" installs the pre-push hook *after* the first push; "App CI alone can be installed
earlier" but there is no `--ci-only`; the dated tool list is repeated in 5 files; `gh` and GitHub-admin
rights missing from the §1.0 tool table; `devops-workflow.md:184` "Everything above" (Stage 6 is
below); `devops-engineer/SKILL.md:87` "GitOps → Argo CD"; `setup-new-project.md:206` broken anchor
(pre-existing). All links/anchors added in the diff resolve; "8 steps + 8 gates" and the symlink loops
are consistent.

---

## Keep — load-bearing, do not change while fixing the rest

- Push-triggered CD (ref = real branch, deployment-branch policies bite); manual dispatch to production refused in code.
- Reuse-or-build: distinguishes `ImageNotFoundException` from AccessDenied, guards the push race, re-scans on re-run.
- Scan before push (`load: true`), separate any-severity secret gate, deploy by digest.
- Fail-fast preflight of variables and the deployment controller before anything is built.
- `permissions: {}` + per-job grants, `persist-credentials: false`, no cache in release builds (once A2 is fixed).
- No `paths:` on required checks; Semgrep `--baseline-commit`; Grype `only-fixed`; printed rollback with the previous revision.
- The tool-evaluation step (`docs/cicd-decisions.md`) — but it must run the pinned *combination* (A1 shipped one day old).

Weaker than it looks: the one-job release (moot "ask once" on private Team-plan repos; wrong for
static builds — F3); reuse keyed on a short tag (A6).

---

## Fix order

**P0 — before `/app-cicd` deploys a production app:** A1 (one line) · A2 (one line per step) · A3 ·
A4 · A5 · A6 · F1 · F2 · F3 · A7 where rotation is deployed.
**P0 — infra:** B1 (local gate blocking + apply from merged main) · B2 (per-root `--tf-vars`) ·
check already-applied environments for the permissive OIDC defaults (A4).
**P1:** B3 · B4 · B5 · B6 · B7 · C1–C8 · F4–F6 · D1–D4.
**P2:** C9–C12 · D5–D7 · B8.

Scratch fixtures from the review: `/tmp/r1-infra`, `/tmp/r1-app`, `/tmp/r2v`, `/tmp/r2g`, `/tmp/r3`.

---

## Fix status — 2026-12-11

All P0 items are fixed in the working tree (uncommitted). Each was verified, not only edited:
`actionlint` 1.7.12 and `zizmor` 1.33.1 (online and offline) are clean on every template;
`shellcheck` is clean on `verify.sh`; `verify.sh` PASSes on the kit.

| ID | Status | What changed | Verified by |
|---|---|---|---|
| A1 | fixed | `zizmor-action` → v0.9.2 (`1b4550e…`, immutable; ships `zizmor-1.33.1.txt`) — the action moved, not the version back. `verify.sh` gate **2b** fails an action/version pair with no lock; `tool-currency.py` reads `with: version:` and checks the lock at the pinned SHA | old pin → `NO lock … FAIL (rc=1)`; new pin → PASS |
| A2 | fixed | every Trivy step in a CD job: `cache: false` + `version: v0.76.2` | — and see **new finding** below |
| A3 | fixed | `deploy/ecs/<env>.env` (plain) + `<env>.secrets` (keys of the app secret), applied authoritatively to the container on every deploy; `APP_SECRETS_ARN` Environment secret; refuses TODOs, duplicates, a name in both files, a malformed ARN | 5 fixture cases (none / secrets without ARN / good / TODO / ARN-as-key) |
| A4 | fixed | spec §8.2 *Application delivery* (template **and** the inline copy in `/spec-architect`); `/iac-implement` Phase 3 writes narrowed deploy roles (`subject_claims` per environment, `attach_default_permissions_policy = false`) in the first apply | heading lists of the two spec templates diff clean |
| A5 | fixed | a `setup` job in all three CD workflows: production only from `vMAJOR.MINOR.PATCH[-suffix]`, commit on `RELEASE_BRANCH` (compare API), and a **successful** run of every `REQUIRED_WORKFLOWS` for that SHA (waits ≤ 30 min). Plan matrix written into rules, README, SKILL, guide, spec | against `zizmorcore/zizmor-action`: main HEAD pass, old main commit pass, Dependabot branch `diverged` → fail; regex accepts/rejects 3/4 cases |
| A6 | fixed | full `$GITHUB_SHA` tag + `org.opencontainers.image.revision` label (ECS, GitOps) | actionlint |
| A7 | fixed | ECS (CODE_DEPLOY) publishes the live AppSpec to `APPSPEC_S3_URI` when set; IAM `s3:PutObject` on that key | actionlint · **infra caveat** below |
| F1 | fixed | lagged prune: hashed assets → pages → invalidate+wait → smoke test → delete only what is outside current ∪ previous release (`_deploy/release-manifest.txt`) | 4-deploy simulation (stub AWS + local server): open tabs keep their scripts; a broken release prunes nothing |
| F2 | fixed | `index.html` required, `MIN_FILES`, smoke test loads every same-origin script/stylesheet/modulepreload and refuses an HTML answer | deploy 4 of the simulation fails on `missing.js` |
| F3 | fixed | static split into `build` (no id-token, no environment) → sha256-checked artifact → `deploy` (AWS CLI only); public build config from committed `deploy/static/<env>.env`, prefix-checked | loader: `DB_PASSWORD` and a heredoc marker refused |
| B1 | **local half fixed; ordering deferred** | `/iac-implement` Phase 4 is now a blocking local gate (install-or-FAIL, tflint errors and Trivy HIGH/CRITICAL stop G3, Trivy per root with tfvars). *Apply only from merged main* is an infra-repo process change, outside the goal of this work (CI/CD for the BE/FE repos) — set aside by the owner on 2026-12-11 | fixture → `LOCAL GATE: FAIL` (AWS-0107) |
| B2 | fixed | Trivy pass 2 per Terraform root with only its own `terraform.tfvars` / `*.auto.tfvars` | fixture: old gate rc 0, new rc 1 on `prod` only, rc 0 after the fix |
| B3 | fixed | blocking Trivy pass prints a table; SARIF a separate report-only pass; uploads gated on `!private \|\| vars.CODE_SCANNING == 'true'` | actionlint · zizmor |
| B5 | iac-scan fixed; ansible-scan open | iac-scan: `permissions: {}`, every `uses:` SHA-pinned, `persist-credentials: false`, setup-trivy with pinned binary and no cache, `timeout-minutes` | zizmor `--min-severity low`: 8 findings → 0 |
| B8 | mostly fixed | `tflint --recursive --init` with `GITHUB_TOKEN`, no `\|\| true`; `timeout-minutes`; `secret-scan.yml` concurrency; iac-scan README wording + check name. Left: `ansible/README.md:17` "path-filtered" | — |

**Found while fixing (new):** `trivy-action` v0.36.0 — still the latest release — installs **Trivy
v0.70.0** by default, inside **GHSA-mcj4-mphf-j9ff** (HIGH, fixed in v0.71.1) plus two medium
advisories. Every pinned *action* SHA was right and the *binary* it installed was vulnerable.
Every Trivy step now sets `version: v0.76.2` (the mature patched line; v0.77.0 is days old), and
`tool-currency.py` reports the binary a step really installs, not only the action pin.

**Also changed:** App CI and the secret scan no longer cancel **branch** runs
(`cancel-in-progress: ${{ github.event_name == 'pull_request' }}`) — with A5 in place, a merge whose
run was cancelled by the next merge could never be released.

**Infra caveats the kit cannot fix (module library, separate repo):**
- `codedeploy` expires objects `appspec_retention_days` (90) after their last write — the rotation
  AppSpec key disappears from a service not deployed for 90 days.
- `s3_frontend` `spa_mode = true` answers missing assets with `index.html` + 200 — the smoke test
  catches it at deploy; the durable fix is `spa_mode = false` + a CloudFront Function.
- `ecs` README says secrets are wired "in CI/CD's taskdef.json" — now true via `deploy/ecs/<env>.secrets`; the README could point there.
- `environments/scheduled_ecs_task_sample` uses `aws_oidc_with_github_actions` at its permissive
  defaults — and any environment already applied that way still trusts `repo:<org>/<repo>:*`.

**Still open — app repos (the goal):** C1 (CodeDeploy scoping is now in the README policy; existing roles still need it) · C2–C12 · F4 · F5 (partly: rollback re-runs the deploy job on its own artifact) · F6 · D1–D7.
**Still open — infra side (deferred):** B1 ordering · B4 (incl. the workstation `betterleaks` 1.4.1 < 1.10.0) · B5 for
`ansible/scan.yml` · B6 · B7.

---

## Fix status — 2026-12-11, second pass (app repos: BE + FE)

The goal of this pass is the BE/FE application CI/CD. Every app-repo item below is fixed in the
working tree (uncommitted) and verified. The templates pass `actionlint` 1.7.12 and pass `zizmor`
1.33.1 online at `--min-severity low` with no findings. `shellcheck` is clean on `verify.sh`.
`verify.sh` PASSes on a fixture whose Dockerfile is not at the repo root. `tool-currency.py` flags
8 of 23 pins as having a newer release, and no pinned version is affected by an advisory.
Dependabot moves those 8 pins in each app repo.

### Backend (ECS)

| ID | Status | What changed | Verified by |
|---|---|---|---|
| C1 | fixed in the kit | The README's deploy-role policy scopes CodeDeploy to the app's own application and deployment group. A role already applied with `"*"` keeps it until its environment is re-applied | — |
| C2 | fixed | An optional `MIGRATE_COMMAND` (JSON array) runs as a one-off task of the **new** revision before the deploy. It uses the service's network config, capacity provider or launch type, and platform version. It polls until the task STOPS (deadline `MIGRATE_TIMEOUT_MINUTES`, then `stop-task`) and judges only the app container's exit code. Its log stream is printed. The README has an **expand-only** section and IAM statements (`ecs:RunTask` conditioned on the cluster, `DescribeTasks`/`StopTask`) | stub AWS: ok (a sidecar's 143 ignored) / exit 1 / image pull failure / ENI failure / timeout → `stop-task` / non-JSON command — all as expected |
| C3 | fixed | `configure-aws-credentials` runs again just before the deploy (`…-deploy` session) | actionlint · zizmor |
| C4 | fixed | Rollback text: it restores image + task definition only; secrets resolve to their current value; migrations stay applied | — |
| C5 | fixed in the kit; one infra item left | Smoke check (`SMOKE_URL`, 6 tries), SNS → AWS Chatbot notification on success **and** failure (`DEPLOY_NOTIFY_TOPIC` is a topic *name*; the ARN is built from the account-ID secret so it never appears in a variable), and alarm-based rollback in "What the infra repo must have". Left for the infra side: `alarm_configuration` in the `codedeploy` module, and an `AfterAllowTestTraffic` hook on the test listener | smoke check against a local server: 200 → pass, 503 → fail with message; notify payload rendered |
| C6 | fixed | README *Release model and hotfixes*. `main` is the release branch and the deploy branches are fed from it. A hotfix branches from the tag, merges into `main`, and is re-tagged. A scanner block on a finding the fix did not introduce is accepted with a time-boxed ignore entry that has an owner and is covered by CODEOWNERS | — |
| C7 | fixed | The deploy concurrency group is `deploy-${{ github.workflow }}-<env>` in all three CD workflows and in `rules/cicd.md` | actionlint |
| C8 | fixed | hadolint `override: error: [DL3002, DL3006, DL3007]`. DL3057 (no HEALTHCHECK) is left out because it flags every stage of a multi-stage build. Instead, App CI inspects the **built image**: an empty user, root or `0` fails, and a missing HEALTHCHECK warns | hadolint 2.15.1: `latest` + `USER root` rc 1; untagged FROM rc 1; good rc 0. Image check: 5 root forms rc 1, 3 non-root forms rc 0 |
| C9 | fixed | `verify.sh` lints the `dockerfile:` App CI actually lints, and FAILs if that file is missing. It uses a local binary only at the pinned version, and the pinned image otherwise. The baseline Grype reads `.grype.yaml`, and the baseline Trivy runs the pinned image on a `docker save` tar with no docker socket | fixture: good → PASS, bad → FAIL, missing file → FAIL; baseline Trivy 2 fixable HIGH on an old alpine |
| C10 | fixed | A `PLATFORM` knob. The release job reads the family's `runtimePlatform.cpuArchitecture` and fails on a mismatch, and it fails when the runner would have to emulate (an `arm64` image needs an ARM64 runner) | 4 architecture/runner cases |
| C11 | fixed | The rollback summary has two blocks: in progress (`stop-deployment`) and completed (`create-deployment` with the previous revision). A human runs it with an **operator role**, because the deploy role trusts only the workflow | rendered |
| C12 | fixed | `CODEOWNERS.template` covers workflows, Dependabot, `deploy/`, the Dockerfile and every ignore/config file of a gate. The branch ruleset requires Code Owner review | — |

### Front end (static)

| ID | Status | What changed | Verified by |
|---|---|---|---|
| F4 | fixed | `SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES`: `'false'` by default, `'true'` for a static repo, where the bundled libraries are devDependencies. The build output gets a Betterleaks `dir` scan, and source maps are refused unless `ALLOW_SOURCE_MAPS` is set | Syft 1.54.0: false → runtime only, true → adds vite. Betterleaks `dir`: clean rc 0, AWS key rc 1 |
| F5 | fixed | Node comes from `.nvmrc` (exact version) in App CI and in the static build. Rollback re-runs the previous release's **`deploy` job**, which ships its own checksummed artifact (30 days). Beyond that window a re-tag rebuilds with the same pinned Node | — |
| F6 | fixed | Caching is classified **per file name**, not per directory. A file counts as hashed when its name ends in a ≥ 8-character token that contains a digit or mixed case, and `.html` never counts. `IMMUTABLE_DIR` covers directories only the bundler writes (`_next/static`). Immutable files are uploaded first, then the rest with `no-cache` | 21 classifier cases. A 4-deploy simulation: `logo.png`/`sw.js` no-cache, `workbox-<hash>.js`/`index-<hash>.js` immutable, lagged prune intact |

### Integration into the workflow docs

| ID | Status | What changed |
|---|---|---|
| D1 | fixed | Spec §8.2 captures the app repos at G1 (pass 1). `pipeline-usage-guide.md` **3c.0** is a walk-through (flow diagram + 6 steps), and 3c.3 spells out the loop back to the infra repo (§8.2 row → G3 → G4 `--note`). The `/iac-implement` G3 report ends with the exact `cd <app-repo> && claude` + `/app-cicd --infra <env-dir>` lines for every §8.2 repo |
| D2 | fixed | "G3c is the review of the app pipeline" (guide, `devops-workflow.md`). It is backed by CODEOWNERS and `/claude-review-setup`. `infrastructure.md` has a §4.2 *Delivery* table (template + `/infra-document`) |
| D3 | deferred | Infra side, together with B1 |
| D4 | fixed | `/iac-implement` writes one non-sensitive `app_deploy_contract` output per app per environment. The ECR repository name is derived from `repository_url`, because the module has no name output. 3c.4 splits the hand-off into the state-access half (`terraform output -json \| jq > contract-<env>.env`) and the GitHub-admin half (`gh variable set --env-file`). A "When the contract changes" paragraph covers renamed outputs, new environments and lab rebuilds |
| D5 | fixed | Guide 3c.5 / SKILL *When to run `/app-cicd`*. The decisions template has an **Owner** field. The upgrade mode has a never-downgrade-a-pin rule. The guideline repo has a new `.github/workflows/kit-currency.yml`: a weekly run of `tool-currency.py --fail-on-risk` over the app-cicd, secret-scan, iac-scan and claude-review templates. It goes red on a **risk** (affected by an advisory, PIN≠TAG, a tag pin or `:latest`, archived, a tool the action cannot install, a failed lookup) and lists newer releases without failing. `ansible/scan.yml` joins once B5 SHA-pins it |
| D6 | fixed | Phase 0 reads `$GUIDELINE/.claude/rules/{cicd,docker,security}.md` explicitly |
| D7 | fixed | The guide's session guidance and FAQ cover the 3c exception. `/secret-scan --setup` runs **before** the first push. `--ci-only` exists. `gh` + `jq` are in the §1.0 tool table. Also fixed: "Everything above" → "Stages 3, 3b and 6", "GitOps via the cluster's existing Argo CD or Flux", and the broken anchor in `setup-new-project.md`. The tool names now live in one place, the kit README → *Tool choices* (with its evaluation date). `README.md`, `devops-workflow.md`, the guide (3c.2 table and FAQ) and `devops-engineer` name the jobs and link there |

**Infra side:** closed in the third pass below.

**Checks for D5/D7:** `--fail-on-risk` returns 0 over the kits (27 pins, 9 with newer releases, none at
risk). A fixture with a tag pin, a SHA whose tag moved, and `trivy-action` with no `version:` returns 1
and names all four risks, including the three advisories against the Trivy v0.70.0 it would install.
With no usable `gh` it returns 1. The workflow passes `actionlint` 1.7.12 and passes `zizmor` 1.33.1
online at `--min-severity low` with no findings. Every in-page anchor in the guide resolves.

---

## Fix status — 2026-12-11, third pass (infra side and module library)

The owner asked for everything left to be decided and finished. All of it is uncommitted: the
guideline repo, plus 8 files in the module library (`terraforms/custom-infrastructure`), which is a
separate repository.

| ID | Status | Decision and change | Verified by |
|---|---|---|---|
| B1 + D3 | fixed | **Decision: the infra repo gets no CD.** An apply is the step that can delete data, and a CI role able to change the whole account is the most valuable credential there is. Instead, production and any shared environment are applied **only from merged `main`**: clean tree, `HEAD == origin/main`, plan from that commit. A lab may be applied before its PR. Plan-on-PR with a read-only role and nightly drift detection are recorded as "not yet", with the trigger for adding them (more than 1–2 people applying, or weekly production changes). Written in `devops-workflow.md` Step 3, `rules/terraform.md`, the guide's G3 checklist, and the `/iac-implement` G3 report (with the one-line check) | — |
| B4 (a) | fixed | `gitleaks.toml` rule `credential-file-committed`: path-only, matching `.vault_pass`, `backend-<env>.hcl`, `.mcp.json`, `credentials.json`, `id_*`, `*.tfstate` and saved plans `tfplan*`/`*.tfplan*`, in every commit that adds or changes one. Example twins (`backend-dev.example.hcl`) are not matched | betterleaks 1.10.1: 4 credential files found in history (one deleted again), twin not flagged; plan files found by both CI and the hook |
| B4 (b) | fixed | `secret-scan.yml`: a push or PR scans `--full-history HEAD`; a weekly schedule and manual runs scan `--all`. Before this, the default `log --all` let a leak on any branch block every PR | fixture: leak on a side branch → default rc 1, HEAD rc 0, `--all` rc 1 |
| B4 (c) | fixed in the hook and the skill; **workstation not upgraded** | The pre-push hook and `/secret-scan` use a betterleaks binary only from 1.10.0 within v1, and otherwise skip it with a warning naming the version. Downloading 1.10.1 into `~/.local/bin` was refused by the permission policy; the command is in the final message | 4 PATH cases: 1.4.1 → skipped, gitleaks ran; fake 1.10.1 → used; fake 2.0.0 → skipped; docker only → image |
| B5 (ansible) | fixed | `ansible/scan.yml`: `permissions: {}` + job `contents: read`, checkout v7.0.1 and setup-python v7.1.0 by SHA, `persist-credentials: false`, `timeout-minutes`, no unpinned `pip install --upgrade pip`. Added to *Kit currency* | actionlint · zizmor pedantic: no findings · tool-currency: no risk |
| B6 | fixed | The targeting guard parses every play's `hosts:` as YAML: `all`, `'*'`, `~.*`, flow and block lists, `all:!x`; a templated value is a warning. Ssh options that disable host verification are caught in any file and variable (`ansible_ssh_common_args`/`_extra_args`, inventory lines, `Option value` form), skipping comment lines | fixture: 5 bad plays + 2 ssh cases → 7 errors, 1 warning; good tree (incl. `web:&prod`, commented-out lines) → rc 0 |
| B7 | fixed | Trivy exceptions are **per Terraform root**: `<root>/.trivyignore.yaml` with `statement` and `expired_at` required. Pass 1 skips the roots; pass 2 scans every root with its own tfvars and exceptions. A repo-wide `.trivyignore` fails the gate, because Trivy would load it for every pass. Same logic in the `/iac-implement` local gate | Confirmed first: a legacy `.trivyignore` let prod pass on a lab exception. New step: lab excepted + prod open → fail on prod; prod fixed → pass; missing statement → fail; expired → the finding returns; legacy file → fail; Dockerfile still scanned in pass 1 |
| B8 | fixed | "path-filtered" wording removed from the ansible README, `verify-chain.md` and `review-checklist.md`; the guide no longer claims iac-scan only runs on `.tf` changes | — |
| C5 (infra half) | fixed in the module | `codedeploy`: `alarm_names` (≤ 10) adds `alarm_configuration` + `DEPLOYMENT_STOP_ON_ALARM`; `termination_wait_time_in_minutes` is a variable (default 1, unchanged). **Decision:** no `AfterAllowTestTraffic` Lambda — with alarm rollback and the pipeline smoke check, its remaining value does not pay for a Lambda + IAM to maintain; it stays in the kit README's *Not covered yet* | `terraform test` with mock providers: defaults unchanged, alarms + wait applied, 11 alarms and retention 0 rejected (4/4 pass); fmt clean; Trivy/Checkov findings identical before and after |
| AppSpec expiry | fixed in the module | `codedeploy.appspec_retention_days` defaults to **`null`** (no expiry of current objects; noncurrent versions still go after 7 days). **This changes the default:** existing callers see an in-place update of the lifecycle rule on their next plan, and it only stops deleting | same test run |
| `spa_mode` | fixed in docs (default unchanged) | The `s3_frontend` module already has a router function (`routing_mode = "spa"`/`"nextjs"`); the fix is to pair it with `spa_mode = false`. The variable description, the module README, the kit README and `/iac-implement` Phase 3 now say so. The default stays `true`, because flipping it would break external callers that rely on it | `terraform validate` |
| `ecs` README | fixed | Points at the kit's `deploy/ecs/<env>.secrets` instead of "CI/CD's taskdef.json" | — |
| Sample OIDC | superseded by the fourth pass | `scheduled_ecs_task_sample` required `github_subject_claims`; the fourth pass replaced that with a fail-closed module and a rebuilt sample | — |

**Found while fixing (new):** `/init-project` did not gitignore saved plans (`tfplan`, `*.tfplan`),
which embed state, so every secret is in cleartext. A saved plan is now gitignored, flagged by the
hook, and caught by the CI path rule.

**Nothing in this review is open.** Left to the owner at the time: commit both repositories and
upgrade the workstation betterleaks — both done in the fourth pass.

---

## Fix status — 2026-12-18, fourth pass (fail-closed OIDC module, reference sample)

The owner's answers: the sample is the reference future environments copy, so fill it with the real
data; other repositories are out of scope, but no future one may repeat the permissive trust; commit.
The workstation betterleaks is now 1.10.1 (owner, checksum verified).

| ID | Status | Decision and change | Verified by |
|---|---|---|---|
| OIDC module | fixed — **breaking** | `aws_oidc_with_github_actions` is fail-closed: `subject_claims` is required and non-nullable, rejects `*`/`?`/empty/malformed, is matched with `StringEquals`, and a precondition requires every claim to name a repo in `github_repositories` under `github_org`. The `repo:<org>/<repo>:*` fallback is gone. `attach_default_permissions_policy` defaults to `false` and its policy document only exists when enabled; `passrole_target_role_arns` defaults to `[]`. A caller that relied on the old defaults now fails at plan with the reason — no library environment did | `terraform test` with mock providers 8/8 (StringEquals with exactly the given claims; wildcard, `?`, empty, malformed, unlisted repo, other org rejected; built-in policy only on opt-in); omitted and `null` claims rejected; Checkov 0 failures (was 3), tflint 0 (was 1) |
| Scheduled-task modules | fixed | The four `scheduled_ecs_task_modules/*` moved into `modules/` — they referenced `../iam_role` and `../ecs_cluster`, which only exist there. `iam_role` gained the `description` and `inline_policies` inputs they were written against (optional, existing callers unchanged). `scheduled_task_eventbridge`: IAM via `aws_iam_policy_document`, `RunTask` limited to the cluster, new `ecs_pass_role_arns` (empty = the previous behaviour). `ecs_scheduled_task`: `ecr_image_uri` must be pinned (`@sha256:` or a tag; `:latest` and untagged rejected). Both need Terraform ≥ 1.9 / AWS ≥ 6 (they already did through `iam_role`; now declared) | module tests: ecs_scheduled_task 4/4, scheduled_task_eventbridge 3/3, iam_role 2/2; `ecs`, `rds`, `codedeploy` (other `iam_role` callers) validate |
| Reference sample | fixed | `environments/scheduled_ecs_task_sample` inits and validates. Real data: Osaka production (`prod`, `ap-northeast-3`, state `osaka-prod`), `liongarden/welfan-remark`, DB port 1433 on `192.168.0.0/24`. The deploy role trusts one claim, derived from `environment` (`prod` → `repo:liongarden/welfan-remark:environment:production`), and may push to its ECR repository only. The DB password is a secret container with the value set out-of-band — no tfvars variable, nothing in state. ECR is IMMUTABLE; the task runs `remark_ai_tool_image` (full commit SHA or digest, validated), and a release is a reviewed change of that value. IAM via policy documents; no unused provider, variable or data source. Committed `terraform.tfvars.example`; README rewritten (it described staging, a rule name and a port that did not match) | mock-provider tests 8/8 (prod and stg claims, tag and digest image, `latest`/short SHA/unknown env/secret-looking env key/`0.0.0.0/0` rejected); Trivy 8 → 6 and Checkov 15 → 8 failures against the old layout, none new |
| Docs | fixed | `/iac-implement`, `/app-cicd`, `/spec-architect`, the spec template, `devops-workflow.md`, the kit README, `security-patterns.md`, `deployment-patterns.md` (its sample CI policy on `Resource "*"` replaced by the per-target pointer) and `module-inventory.md` (iam_role and scheduled modules had inputs that never existed) describe the module as it now is. Library `MODULES.md` lists the moved modules | links and anchors resolve |
| Kit hardening (security review of this pass) | fixed | Secret-scan CI path rule widened to the pre-push hook's list (`.pem`/`.p12`/`.pfx`, tfstate, tfplan, `backend-*.hcl`, vault files) — the hook blocked them locally while CI let them through. `iac-scan`: `.trivyignore.yaml` entries are parsed, not grepped (id, non-empty statement, `expired_at` at most a year out, no unknown key, valid YAML), pass 2 runs every scanner rather than Terraform only, Checkov is pinned; `/iac-implement`'s local gate mirrors it. `/app-cicd`: every Python helper runs `python3 -I`, so a `json.py` committed to the app repo cannot replace the stdlib inside a scan or deploy job. GitOps production gets its own repo, its own GitHub App and a reviewed-PR ruleset — one credential for every environment made the production PR a convention, not a control | betterleaks rule on a fixture (8 credential files flagged, `.example` twins not); the Trivy step on 9 fixtures (expired, empty statement, flow style, unknown key, malformed, privileged Pod in a production root — all fail; valid passes); preflight with a planted `json.py`; actionlint 1.7.12, shellcheck, zizmor clean |
| Secret scan vs `deploy/ecs/<env>.secrets` | fixed | Found by this pass's own branch scan: the `.secrets` file `/app-cicd` writes (`NAME=<key>`) tripped betterleaks' `generic-password`, so the required check would have failed every ECS app repo's first PR. `.gitleaks.toml` allowlists that path AND a lowercase snake_case key only (now `[[allowlists]]`); the ECS CD enforces the same key shape. gitleaks < 8.25.0 ignores `[[allowlists]]`, so the hook and `/secret-scan` skip it for the Docker image | fixtures on betterleaks 1.10.1 (binary + image) and gitleaks 8.30.1: key names pass, a real value / an uppercase key / the same line in `.env` are reported; hook end to end (old gitleaks skipped, a real value blocks); CD validator rejects 5 wrong shapes; branch scan `e2e537c..HEAD` clean |

**Applying the sample to the live Osaka production state** (from wherever it is applied today) would
change real resources: the deploy role would trust only the `production` environment (the current
`welfan-remark` workflow runs without `environment:`, so it would need that line), the
secret-version resource would leave state (the value stays current — the provider skips removing the
`AWSCURRENT` label), ECR would become IMMUTABLE, and `ManagedBy` would read `Terraform`. That is a
G3 plan review for whoever runs it; this pass changed code only.
