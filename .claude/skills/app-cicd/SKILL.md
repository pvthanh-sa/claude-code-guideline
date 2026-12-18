---
name: app-cicd
description: 'Stage 3c of the DevOps pipeline — the deliver sibling of /iac-implement (provision) and /ansible-implement (configure). Installs a production CI/CD pipeline into an APPLICATION repo (server or client). First EVALUATES each tool for this repo (fit, what the org already runs, latest release, advisories against the pinned version, licence, first-run signal) and records the decisions in docs/cicd-decisions.md; the kit defaults (Semgrep CE, Syft + Grype, hadolint + Trivy, actionlint + zizmor, SonarQube only with a server) are a starting point, not a bundle. Then installs App CI and one CD workflow matched to the platform — ECR → ECS (CodeDeploy blue/green or rolling), ECR → GitOps repo synced by the controller the cluster already runs (Argo CD or Flux), or S3 + CloudFront — wired to Terraform outputs through GitHub Environments over OIDC, verified with the same tools CI runs, and STOPS at human gate G3c. Never commits, pushes, changes GitHub settings, or calls AWS.'
disable-model-invocation: true
allowed-tools: Read, Glob, Grep, Bash, Write, Edit
argument-hint: '[--target ecs|gitops|static] [--infra <terraform-env-dir>] [--ci-only] [--upgrade]'
---

# App CI/CD — Stage 3c (Deliver gate)

Terraform provisions, Ansible configures, **this stage delivers**: it gives each server/client repo
the pipeline that tests, scans and ships it onto the infrastructure the infra repo created. It runs
**in the application repo**, once per repo, after the infra it deploys to has been applied:

```
infra repo:  G3 /iac-implement → [you apply] → (G3b) → G4 /infra-review → G5 → G6
                                     │ ECR repo · OIDC deploy role · ECS service | EKS (+ its GitOps controller) | S3 + CloudFront
                                     ▼
app repos:   G3c /app-cicd   (server repo, client repo, … — each its own session)  → G6 /secret-scan
```

> **Human gate G3c:** this skill writes workflow and config files, verifies them, prepares the
> GitHub/Terraform wiring as commands, and then **STOPS**. It never `git commit`s or pushes, never
> runs `gh secret set` / `gh variable set` / `gh api`, never creates environments or rulesets, never
> calls `aws` or `terraform`, and never triggers a workflow. The human does all of that after G3c.

> **Terraform provisions, the pipeline delivers.** A deploy that needs a resource which does not
> exist yet (ECR repository, OIDC role, ECS service, bucket) is an infra change: list it for
> `/iac-implement` in the infra repo. Never create AWS resources from a workflow.

The kit (templates, the full rationale, every tool choice and its alternatives) is
`knowledge/templates/app-cicd/README.md` in the guideline repo. Read it before the first run.

> **The kit is a starting point evaluated on a date, not a bundle to copy.** What every app repo must
> have is a set of *capabilities* (`rules/cicd.md` → *Application Pipelines*). Which tool provides
> each one is decided **for this repo** in Phase 1b — the kit default wins only when it passes the
> same checks as any alternative. A deploy path follows the platform the repo runs on; nothing here
> introduces a platform component (a GitOps controller, a SonarQube server) the infra does not have.

## Rules for this run

- **Write files only.** Everything that touches GitHub settings, AWS, or git history is printed for
  the human in Phase 4.
- **Decide, don't present menus.** Use the defaults below and report each decision with its reason.
  Ask only for what the repo cannot answer — in practice: which branch deploys to which environment
  when the repo has no `develop`/`staging`, the GitOps repo for `--target gitops`, and the
  `<org>/<repo>` the OIDC trust policy must name.
- **Never invent a fact.** A build command comes from `package.json`/`pyproject.toml`/…, a runtime
  version from `.nvmrc`/`engines`/the Dockerfile, an output directory from the framework config.
  Not found → say so and leave the placeholder with a `TODO(app-cicd)` comment.
- **Never overwrite what a team edited.** `git status` first; leave unrelated changes alone. A file
  that exists and differs from the template is shown as a diff and changed only with consent.
- **Never weaken a gate to get green.** If verify fails on a workflow you wrote, fix the workflow.
  If a scanner flags the code, that is a finding for the human, not a threshold to raise.
- **Never print a secret** while reading `.env*` or config — key names only.

---

## Phase 0: Preflight

```bash
SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/app-cicd}" 2>/dev/null)"
GUIDELINE="$(dirname "$(dirname "$(dirname "$SK")")")"
KIT="$GUIDELINE/knowledge/templates/app-cicd"
SS="$GUIDELINE/knowledge/templates/secret-scan"
test -f "$KIT/app-ci.yml" && test -f "$SS/secret-scan.yml" || {
  echo "ERROR: kit not found at '$KIT' (resolved from '$SK')."
  echo "  /app-cicd must be SYMLINKED from the guideline repo, not copied (Guide §1.1)."; exit 1; }
bash "$SK/scripts/preflight.sh" --repo "$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
git status --short
```

Shell state does not persist between Bash calls — re-declare `SK`/`KIT`/`SS` in every call.

**Read the rules from the guideline repo, explicitly.** An app repo has no `.claude/rules/` of its own
(it does not get `/init-project` — that sets up an *infra* project), so nothing loads them for you:
read `$GUIDELINE/.claude/rules/cicd.md` (the requirement, tool criteria, invariants),
`$GUIDELINE/.claude/rules/docker.md` and `$GUIDELINE/.claude/rules/security.md` before deciding
anything. When this document says `rules/…`, it means those files.

Then read, do not skim: the `Dockerfile`, `package.json` scripts (or the ecosystem's equivalent),
every existing `.github/workflows/*.yml` (what does CI already do? extend it, don't duplicate it),
`CLAUDE.md`, any `docs/specs/*.spec.md`, and `.env.example` (key names only).

With `--infra <dir>`: read that Terraform environment's `outputs.tf` and the module calls in
`main.tf` (`ecr_private_registry`, `aws_oidc_with_github_actions`, `ecs`, `codedeploy`,
`s3_frontend`, `cloudfront`). Read **names**, never run `terraform output` — it needs state access
and `-json` prints sensitive outputs in clear text. The human runs the `-raw` commands in Phase 4.

## Phase 1: Decide — and say why

| Decision | Default | Overridden by |
|---|---|---|
| **Repo kind** | `Dockerfile` at root → **server**; no Dockerfile + a `build` script producing static files → **static client**; a client that runs a server (Next.js SSR, Nuxt SSR) and has a Dockerfile → **server** | — |
| **Target** | follows the platform the infra provides — server on ECS → **ecs** (house default; the module library's `ecs` service uses the CODE_DEPLOY controller → CodeDeploy blue/green); server on Kubernetes **whose cluster already runs a GitOps controller (Argo CD or Flux)** → **gitops**; static client → **static**. Kubernetes **without** a controller, or any other platform (Lambda, App Runner, on-prem) → no template fits: stop and propose (see below) | `--target` |
| **Branch → environment** | `develop`→develop, `staging`→staging, `demo`→demo (whichever exist), `v*` tag → **production**; `workflow_dispatch` lists the non-prod ones only | the repo's branches; ask when none of these exist |
| **Build/test** | the repo's own scripts — see `references/build-snippets.md` | — |
| **Static output** | `BUILD_DIR` + `IMMUTABLE_DIR` (a directory only the bundler writes): Vite `dist` + *(none — its `assets/` also receives `public/assets/*`)* · CRA `build` + `static` · Next export `out` + `_next/static` · Nuxt generate `.output/public` + `_nuxt` · Angular `dist/<project>/browser` + *(none)*. Outside `IMMUTABLE_DIR` the workflow decides per file name | the framework config (`build.outDir`, `distDir`, `assetsDir`, …) |
| **Migrations** (ecs) | the repo's own migrate command — a `migrate`/`db:migrate` script, `prisma migrate deploy`, `knex migrate:latest`, `alembic upgrade head`, `rails db:migrate`, `flyway migrate` — run by the image's entrypoint user; none found → `MIGRATE_COMMAND: ''` and say so | — |
| **CPU** | `PLATFORM` from the infra: the `ecs` module's `cpu_architecture` (or the node groups for gitops); ARM64 → `linux/arm64` and `runs-on: ubuntu-24.04-arm` for the release job | — |

**Kubernetes with no GitOps controller.** Adding Argo CD or Flux is an infrastructure decision
(spec, G1), not something a pipeline installs on the side. Propose the best option for this case
with the trade-off — typically a CI deploy (`helm upgrade --atomic`, OIDC → an EKS access entry
scoped to the app's namespace) for one cluster and a small team; a controller when there are several
clusters/environments or Git must be the audit trail — and wait for the human's choice. The kit has
no template for the CI-deploy variant yet; author it with the `kubernetes-specialist` skill, holding
it to the same invariants (digest, scan before push, one release job, OIDC per environment).

Flag, do not fix:
- **No lockfile** → the dependency scan sees nothing (Grype reads what is *locked*). Committing one
  is the team's change; say the SCA gate is blind until then.
- **Multiple Dockerfiles / a monorepo** → handle the one service the human names; the kit installs
  one CD workflow per deployable. Ask which.
- **Renovate already configured** → do not add Dependabot version updates; say Renovate must pin
  actions by digest (`helpers:pinGitHubActionDigests`) to keep the SHA pins current.
- **An existing CD workflow** → do not install a second deploy path beside it. Show both, recommend,
  and ask before replacing.

## Phase 1b: Evaluate the tools — before anything is installed

For every capability (SAST · dependency scan · secret scan · Dockerfile lint · image scan · workflow
audit · dependency updates · deploy), decide the tool **for this repo** against the criteria in
`rules/cicd.md` → *Choosing a tool*. Evidence, not memory:

1. **Currency and trust of every pin** — latest release, its date, advisories that hit the pinned
   version, and whether each SHA really is the tag its comment claims:
   ```bash
   SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/app-cicd}" 2>/dev/null)"
   KIT="$(dirname "$(dirname "$(dirname "$SK")")")/knowledge/templates/app-cicd"
   python3 -I "$SK/scripts/tool-currency.py" "$KIT" "$KIT/../secret-scan/secret-scan.yml"
   ```
   A flag means *read the release notes or the advisory*, then decide: keep, bump (resolve the new SHA
   with the snippet in `references/build-snippets.md`), or replace the tool. A brand-new major waits
   for its first patch release unless it fixes something that affects you.
2. **Recent incidents** — when web search is available, search each tool for compromise /
   vulnerability news from the last ~90 days. Advisories lag incidents by days.
3. **Fit** — the repo's languages are covered by the SAST ruleset; its lockfile types are read by the
   SCA tool (no lockfile → the dependency scan is blind; say so); the deploy target exists.
4. **Already in place** — `existing_sonar_config`, `existing_renovate`, and any existing workflow
   using CodeQL, Snyk, SonarQube, Dependabot (`grep -lE 'codeql|snyk|sonar' .github/workflows/*`),
   plus what CLAUDE.md or the spec says the org runs. An org-standard tool replaces the kit's job for
   that capability — do not run both without a written reason.
5. **Licence, data, cost** — nothing that uploads the code or needs a paid seat without the human's
   yes. Whether the org *has* a SonarQube server, GitHub Code Security or a Snyk licence is a fact
   only the human holds: ask when the repo does not say.

Replacing a default keeps the job's **contract**: same blocking policy, SARIF/step-summary output,
SHA-pinned, and a job name you then list as the required check.

Write `docs/cicd-decisions.md` from `$KIT/cicd-decisions.template.md` — every row filled, the
`tool-currency.py` table pasted as evidence, a re-evaluation date. It is part of what G3c approves.

## Phase 2: Install and fit

| File in the app repo | Source | Server/ecs | Server/gitops | Static |
|---|---|:-:|:-:|:-:|
| `.github/workflows/app-ci.yml` | `$KIT/app-ci.yml`, fitted | ✓ | ✓ | ✓ (no `container` job) |
| `.github/workflows/app-cd-ecs.yml` | `$KIT/app-cd-ecs.yml`, fitted | ✓ | | |
| `.github/workflows/app-cd-gitops.yml` | `$KIT/app-cd-gitops.yml`, fitted (Argo CD or Flux syncs it) | | ✓ | |
| `docs/cicd-decisions.md` | `$KIT/cicd-decisions.template.md`, filled in Phase 1b | ✓ | ✓ | ✓ |
| `.github/workflows/app-cd-static.yml` | `$KIT/app-cd-static.yml`, fitted | | | ✓ |
| `.github/workflows/secret-scan.yml` | `$SS/secret-scan.yml`, **verbatim** | ✓ | ✓ | ✓ |
| `.gitleaks.toml` | `$SS/gitleaks.toml`, **verbatim** (keep an existing one) | ✓ | ✓ | ✓ |
| `.github/dependabot.yml` | `$KIT/dependabot.yml`, ecosystems fitted (merge into an existing one) | ✓ | ✓ | ✓ |
| `.hadolint.yaml` | `$KIT/hadolint.yaml` if absent | ✓ | ✓ | |
| `.grype.yaml` | `$KIT/grype.yaml` if absent | ✓ | ✓ | ✓ |
| `deploy/ecs/<env>.env` + `deploy/ecs/<env>.secrets` | written from `.env.example` (below) | ✓ | | |
| `deploy/static/<env>.env` | written from `.env.example` (below) | | | ✓ |
| `.github/CODEOWNERS` | `$KIT/CODEOWNERS.template`, owner left as `TODO(app-cicd)` (merge into an existing one) | ✓ | ✓ | ✓ |

`secret-scan.yml` and `.gitleaks.toml` are the **same files** `/secret-scan --setup` installs —
identical bytes, so a later G6 run reports them current instead of fighting over them. The kit adds
no second secret scanner.

Fitting — edit only these places, and keep every `uses:` SHA pin and its `# vX.Y.Z` comment:

1. **`app-ci.yml`** — `on.push.branches` = the long-lived branches that exist; the
   `app-cicd:build-test` block = the repo's commands, on the **exact** Node version the release uses
   (`node-version-file: .nvmrc`, or `node-version: '<exact>'` from `engines`); static client → delete
   the `container` job and set `SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES: 'true'` in `dependencies`;
   Dockerfile not at the root → set `dockerfile:` and `context:` (`verify.sh` lints the path you set).
2. **`app-cd-*.yml`** — `on.push.branches`, the `case` in `setup`, and `workflow_dispatch` options
   all from the branch → environment map (production only ever from a release tag). In `setup`:
   `RELEASE_BRANCH` when releases are tagged from a branch other than the default, and
   `REQUIRED_WORKFLOWS` = the workflow files behind the required checks (Phase 1b may have added one —
   a SonarQube or CodeQL workflow belongs in the list).
3. **`app-cd-static.yml`** — the `app-cicd:build` block (release build: dependency cache **off**,
   exact Node version), `BUILD_DIR`, `MIN_FILES`, `IMMUTABLE_DIR`, `PUBLIC_PREFIXES` = the framework's
   prefix only. `ALLOW_SOURCE_MAPS` stays `'false'`; when the repo uploads maps to an error tracker,
   that upload and a `find "$BUILD_DIR" -name '*.map' -delete` go at the end of the build block.
   **`app-cd-ecs.yml`** — `PLATFORM` and `MIGRATE_COMMAND` (Phase 1); ARM64 → the release job's
   `runs-on: ubuntu-24.04-arm`.
4. **`deploy/static/<env>.env`** (static) — one `NAME=` line per public build variable in
   `.env.example` with the framework's prefix (`VITE_*`, `NEXT_PUBLIC_*`, …). Fill a value only when
   `.env.example` or the infra outputs give it for that environment; otherwise
   `NAME=TODO(app-cicd)` — the build refuses a placeholder. Never a secret: whatever is here is
   readable by anyone who loads the site.
5. **`deploy/ecs/<env>.env` + `.secrets`** (ecs) — sort each `.env.example` key: configuration →
   `<env>.env` as `NAME=value` (`TODO(app-cicd)` when unknown); credentials (password, token, key,
   DSN with a password) → `<env>.secrets` as `NAME=<key in the app secret>`, the key being the name in
   lowercase `snake_case` (`DB_PASSWORD=db_password`) — required, not a convention: the CD rejects
   any other shape, and `.gitleaks.toml` lets only that shape through in this file. Ask nothing you
   can read; anything you cannot classify goes to `.env` as a TODO and into the report. Once these files exist they are **authoritative** — a key not listed is removed
   from the container on the next deploy — so an existing service's current environment must be
   read first (`aws ecs describe-task-definition`, by the human) and carried into them.
6. **`dependabot.yml`** — keep `github-actions`; keep only the ecosystems the repo uses (+ `docker`
   when there is a Dockerfile).
7. **`CODEOWNERS`** — the owner of delivery is a fact only the human holds: leave `TODO(app-cicd)` and
   list it under Open TODOs.

A runtime, output directory or command you could not find stays as a `# TODO(app-cicd): …` line —
and appears in the Phase 5 report, so it is not mistaken for done.

## Phase 3: Verify — the same tools CI runs

```bash
SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/app-cicd}" 2>/dev/null)"
bash "$SK/scripts/verify.sh" --repo "$(git rev-parse --show-toplevel)" --baseline
```

- **Exit 0** — actionlint, zizmor (medium+) and hadolint pass. Continue.
- **Exit 1** — fix what you wrote and rerun. Never edit a threshold or add an ignore to pass.
- **Exit 2** — a gate could not run (no working binary and no Docker). That is a **FAIL** with its
  cause, never "skipped". Report it and stop.

The baseline numbers (Semgrep, Grype, Trivy over the current code) are not a gate here — they are
what the **first CI run** will say. When they predict a red first run (an old base image with 10
fixable HIGH, a vulnerable lockfile), say so with the cheapest fix (bump the base image, `npm audit
fix`). Accepting a risk instead is the human's call, recorded in `.grype.yaml` / `.trivyignore` with
a reason and a revisit date — never by you, silently.

The baseline builds the Dockerfile and runs Semgrep against a clean clone of `HEAD`, so commit-less
local files are not part of the answer. It runs the **kit defaults**; for a capability Phase 1b gave
to another tool, run that tool once the same way and report its numbers instead.

## Phase 4: Prepare the wiring — printed, never executed

### 4.1 What the infra repo must provide (the Terraform contract)

Table from README §"Terraform → GitHub Environment", narrowed to the chosen target. With `--infra`,
put the **real output names** you found next to each variable; anything missing is a line item for
`/iac-implement` in the infra repo. Always state:

- **OIDC role per environment** — module `aws_oidc_with_github_actions` with
  `subject_claims = ["repo:<org>/<repo>:environment:<env>"]` (required and exact — the module
  rejects wildcards) plus the least-privilege policy for the target (README §IAM) attached to
  `iam_role_name`; the role has no permissions of its own. `attach_default_permissions_policy = true`
  is a lab-only `Resource: "*"` policy across ECR/ECS/S3/CloudFront — never for an app repo.
- **Deploy roles may already exist** — when the spec listed this repo in §8.2, `/iac-implement`
  created them narrowed at G3; check `terraform output` before asking for new ones.
- **ECR** — `image_tag_mutability = "IMMUTABLE"`; the pipeline pushes the full-SHA tag only and
  deploys by digest.
- **App secret** (target `ecs`, when `deploy/ecs/<env>.secrets` exists) — `ecs` with
  `create_app_secret = true`; `app_secrets_arn` → Environment **secret** `APP_SECRETS_ARN`; every key
  listed in `.secrets` populated before the first deploy (module README → *Secrets*).
- **Rotation AppSpec** (only where `rds_rotation_rollout` runs in `codedeploy_s3_appspec` mode) —
  `APPSPEC_S3_URI` = `s3://<codedeploy s3_bucket_name>/<its s3_key>` and `s3:PutObject` on that key.
- **`app_deploy_contract`** — the infra environment's output that carries every non-sensitive
  variable for this repo in one map (`/iac-implement` writes it for §8.2 repos). Missing → a line item
  for `/iac-implement`; until then, the per-variable commands.
- **Optional, ecs:** `MIGRATE_COMMAND` set → `ecs:RunTask`/`DescribeTasks`/`StopTask` (README → IAM);
  `SMOKE_URL`; `DEPLOY_NOTIFY_TOPIC` (the `chatbot_slack` topic name) + `sns:Publish`; for production,
  alarm-based rollback in the `codedeploy` module (README → *What the infra repo must have*).
- **CodeDeploy** (target `ecs`, CODE_DEPLOY controller) — the `codedeploy` module exposes no name
  outputs: `CODEDEPLOY_APPLICATION` = the module's `app_name` input, `CODEDEPLOY_DEPLOYMENT_GROUP` =
  `<app_name>-dg`.

### 4.2 GitHub commands for the human

Generate, for each environment, the exact commands (README §"GitHub setup" has the full set):
create the environment and its deployment-branch policy; load the variables from
`app_deploy_contract` (`terraform output -json … | jq … > contract-<env>.env` then
`gh variable set --env-file`) — or, without that output, one `gh variable set … --body
"$(terraform -chdir=<infra-env-dir> output -raw <name>)"` per variable; `gh secret set AWS_ACCOUNT_ID`
(+ `APP_SECRETS_ARN`); a tag ruleset restricting who may create `v*`; a branch ruleset requiring Code
Owner review; required reviewers on production **where the plan has them**; and the required status
checks — the job names of what Phase 1b chose. With the kit defaults: `build / test`, `sast (semgrep)`,
`dependencies (syft + grype)`, `container (hadolint, build, trivy)` (server),
`workflow-lint (actionlint + zizmor)`, `secret-scan`.

**State the GitHub plan before promising a gate.** On a private repo, Free has no environments (the
per-environment OIDC trust cannot work — stop and say so); Pro/Team have environments, branch
policies and rulesets but no Required reviewers; Enterprise Cloud has all. Whatever the plan, the CD
`setup` job deploys to production only a release tag whose commit is on `RELEASE_BRANCH` and passed
`REQUIRED_WORKFLOWS`. Print the check for the human to run after setup — an empty list means no
approval gate:

```bash
gh api "repos/$REPO/environments/production" --jq '[.protection_rules[].type]'
```

## Phase 5: STOP at Gate G3c

Report, then stop:

```
## /app-cicd — <repo>  (<server|static client>, target <ecs|gitops|static>)

Decisions        <kind / target / branch→env / build commands — each with its reason>
Tools            <capability → tool, kept default or replaced, and why — docs/cicd-decisions.md>
Currency         <tool-currency.py: n pins checked, flags and what was done about each>
Files            <created | fitted | kept (existing) | diff shown>
Verify           actionlint PASS · zizmor PASS · hadolint PASS|n/a
First CI run     semgrep <n blocking> · grype <n> · trivy <n>  → <green | red: why, cheapest fix>
Open TODOs       <every TODO(app-cicd) left in a file — deploy/*/<env>.* included>
Production gate  <plan: Free|Pro/Team|Enterprise → what gates production: pipeline checks + ruleset (+ reviewers)>
Infra needs      <missing outputs/resources → /iac-implement>
You run next     1) infra prerequisites  2) GitHub environments/vars/secrets (commands above)
                 3) /secret-scan --setup — the local pre-push hook, BEFORE the first push (G6)
                 4) commit on a branch → open a PR → App CI runs → set the required checks
                 5) merge → App CD deploys to develop
```

**→ Gate G3c — you decide.** Approve → you commit on a branch and open the PR; App CI runs on it.
The first deploy happens when **you** merge. Claude does not commit, push, or configure GitHub.

## CI only (`--ci-only`)

For a repo whose infrastructure does not exist yet (before Stage 3's apply), or that is not deployed
by this pipeline: Phases 0–3 and 5 with `app-ci.yml`, `secret-scan.yml`, `.gitleaks.toml`,
`dependabot.yml`, `.hadolint.yaml`, `.grype.yaml`, `CODEOWNERS` and `docs/cicd-decisions.md` only — no
CD workflow, no `deploy/` files, no Phase 4 contract. Run `/app-cicd` again (no flag) once the infra is
applied; it adds the CD side and leaves the CI files as they are unless they drifted.

## When to run `/app-cicd`

| Moment | Run |
|---|---|
| New app repo, its infra applied | `/app-cicd --infra <env-dir>` |
| New app repo, infra not applied yet | `/app-cicd --ci-only` now, the full run after apply |
| A new environment for an existing app | infra: §8.2 row + G3 apply; app: GitHub setup steps 1–3 for it (no re-run needed) |
| The platform changed (ECS → Kubernetes, a GitOps controller added) | `/app-cicd --infra <env-dir> --target …` — replaces the CD workflow, shown as a diff |
| `docs/cicd-decisions.md` revisit date reached, or an advisory hits a pinned tool | `/app-cicd --upgrade` |
| The guideline repo's *Kit currency* run (`.github/workflows/kit-currency.yml`, weekly) is red | fix the kit template first, then `/app-cicd --upgrade` in each repo installed from it |

The revisit date has an owner (the decisions file names them); `/infra-review` does not cover app
repos. What does remind: Dependabot in each app repo, and *Kit currency* for the kit's own pins
(`tool-currency.py --fail-on-risk` — red on a risk, newer releases only listed).

## Upgrade mode (`--upgrade`)

Run Phases 0–3 against the current kit, Phase 1b included — an upgrade is exactly when a pinned
tool may have gone stale, been superseded, or picked up an advisory. Update `docs/cicd-decisions.md`. For each installed file: verbatim files (`secret-scan.yml`,
`.gitleaks.toml`) are refreshed when they drifted from the template; fitted files are re-fitted from
the new template **carrying the repo's own choices forward** (build block, branch map, extra steps
the team added) and shown as a diff before writing. Never drop a team's addition silently.

**Never downgrade a pin.** The app repo's Dependabot may have moved an action or image past the kit;
the kit is a snapshot. For every pin, keep the newer of the two (by release, not by SHA order) unless
`tool-currency.py` flags the newer one — and say which side each pin came from.
