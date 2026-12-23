# App CI/CD kit (Stage 3c — deliver)

The CI/CD pipeline for **application repos** — the server (API) and the client (front end) that run
on the infrastructure the infra repo provisions. The infra pipeline already gates Terraform
(`iac-scan.yml`), Ansible (`ansible-scan.yml`) and secrets (`secret-scan.yml`); this kit is the
missing half: test, scan and ship the code itself.

Install it with **`/app-cicd`** inside the app repo (evaluates the tools for that repo, fits the
templates, verifies them, stops at gate G3c), or by hand from this directory.

> **Defaults, not a bundle.** Every tool below is the result of an evaluation on a date (see *Tool
> choices*), and it is re-evaluated for each repo before it is used: does it fit this repo, does the
> org already run something for this job, is the pinned release current and free of advisories, is
> its licence and data handling acceptable, is its first-run signal usable. What is fixed is the set
> of **capabilities** every app pipeline must have (`rules/cicd.md` → *Application Pipelines*), not
> the tools. Likewise the deploy path follows the platform the app runs on — the GitOps template
> serves a cluster that already runs Argo CD **or** Flux; it is not a reason to add one.

```
                 PR opened / updated                          merge to develop|staging · release tag vX.Y.Z
                        │                                                         │
          ┌─────────────▼─────────────┐                             ┌─────────────▼─────────────┐
          │  App CI   (app-ci.yml)     │  all REQUIRED checks        │  App CD   (app-cd-*.yml)   │
          ├────────────────────────────┤                             ├────────────────────────────┤
          │ build / test               │                             │ setup: branch|tag → env;   │
          │ sast         Semgrep CE    │                             │  prod: merged + CI green   │
          │                            │                             │ release  (GitHub Env gate) │
          │ dependencies Syft → Grype  │                             │  ├ reuse image or build    │
          │ container    hadolint →    │                             │  ├ Trivy gate (pre-push)   │
          │              build → Trivy │                             │  ├ push to ECR, by digest  │
          │ workflow-lint actionlint + │                             │  ├ SBOM (Syft) artifact    │
          │              zizmor        │                             │  ├ migration (ECS, opt.)   │
          │                            │                             │  └ deploy:                 │
          │ sonarqube   (only if a     │                             │     ECS  (CodeDeploy b/g)  │
          │              server exists)│                             │     GitOps repo → Argo CD  │
          │                            │                             │       or Flux → Kubernetes │
          ├────────────────────────────┤                             │     S3 + CloudFront        │
          │                            │                             │     Lambda version → alias │
          │ secret-scan.yml Betterleaks│  (shared with Stage 6)      └────────────────────────────┘
          └────────────────────────────┘
```

## Contents

| File | Goes to | For |
|---|---|---|
| `app-ci.yml` | `.github/workflows/` | every app repo |
| `app-cd-ecs.yml` | `.github/workflows/` | server → ECR → ECS (Fargate) |
| `app-cd-gitops.yml` | `.github/workflows/` | server → ECR → GitOps repo → the cluster's controller (Argo CD or Flux) → Kubernetes |
| `app-cd-static.yml` | `.github/workflows/` | static client → S3 → CloudFront |
| `app-cd-lambda.yml` | `.github/workflows/` | zip-packaged function → Lambda version → alias |
| `../secret-scan/secret-scan.yml` + `gitleaks.toml` | `.github/workflows/`, `.gitleaks.toml` | every repo — the Stage 6 files, unchanged |
| `../secret-scan/pre-commit` | `.githooks/pre-commit` | `--local` only (no remote, so no pre-push) — unchanged; `core.hooksPath` set in every clone |
| `dependabot.yml` | `.github/` | every repo — keeps the SHA pins current |
| `hadolint.yaml` | `.hadolint.yaml` | server |
| `CODEOWNERS.template` | `.github/CODEOWNERS` (merged) | every repo — a second person reviews workflow, deploy-config and ignore-file changes |
| `grype.yaml` | `.grype.yaml` | every repo — accepted dependency risks |
| `argocd-application.example.yaml` / `flux-kustomization.example.yaml` | the **GitOps** repo | target `gitops` — whichever controller the cluster runs |
| `cicd-decisions.template.md` | `docs/cicd-decisions.md` | every repo — the tool evaluation, filled by `/app-cicd` |
| *(written by `/app-cicd`)* | `deploy/ecs/<env>.env`, `deploy/ecs/<env>.secrets` | ecs — the container's runtime config (see *Runtime config and secrets*) |
| *(written by `/app-cicd`)* | `deploy/static/<env>.env` | static — public build config per environment |
| *(written by `/app-cicd`)* | `deploy/lambda/smoke-event.json` | lambda — the read-only request each new version must answer before it gets traffic |

---

## Tool choices — the evaluated defaults, and when to switch

**Snapshot: evaluated 2026-11-23** for a team **without** a SonarQube server, GitHub Advanced
Security or a commercial scanner licence. A snapshot ages: `/app-cicd` re-runs the evaluation for each
repo (Phase 1b) and records the outcome in that repo's `docs/cicd-decisions.md`. Between evaluations
the guideline repo's [`kit-currency.yml`](../../../.github/workflows/kit-currency.yml) checks every pin
of this kit weekly (`tool-currency.py --fail-on-risk`): it goes red on a risk — an advisory against
the pinned version, a SHA that is not its tag, an archived upstream, a tool the action cannot
install — and lists newer releases in its summary without failing. A red run means: fix the
template here, then `/app-cicd --upgrade` in the repos installed from it. The criteria:

| Criterion | What is checked | How |
|---|---|---|
| Fit | the repo's languages, lockfiles, platform; no server/licence the team lacks | preflight + reading the repo |
| Already in place | an org-standard tool for the same job wins over a second one | existing workflows, CLAUDE.md, spec, asking |
| Current and maintained | latest release + date; archived; no release in ~12 months | `tool-currency.py` |
| Trustworthy | advisories hitting the pinned version; SHA really is the claimed tag; recent incidents | `tool-currency.py` + a news search |
| Licence and data | internal use allowed; nothing about the code leaves by default | the project's licence/docs |
| Signal | first run on the current code is red only for real, fixable reasons | `verify.sh --baseline` |

*Latest* is evidence, not the decision: a brand-new major (a rewrite, a changed CLI) waits for its
first patch releases before it gates production, unless it fixes something that affects you.

Each row says what would change the answer.

| Stage | Chosen | Why | Use instead when |
|---|---|---|---|
| SAST | **Semgrep CE** (`p/default`, `--metrics=off`) | No server, no account, no token. On a PR it reports only findings the PR **introduces** (`--baseline-commit`), so it can block from day one without first fixing the backlog. SARIF for the Security tab. | **Opengrep** (LGPL fork of Semgrep CE, vendor consortium, inter-file taint since v2.0 — released Nov 2026; give it a few patch releases) if you want that analysis or prefer consortium governance; it is CLI-compatible. **CodeQL** if the repo is public or you have GitHub Code Security — turn on *default setup* in Settings, no YAML. |
| SAST (gate) | **SonarQube** — *off by default* | Only meaningful with a server (self-hosted, or SonarQube Cloud). The job self-enables when `vars.SONAR_HOST_URL` is set. | You already run SonarQube: set `SONAR_HOST_URL` + `SONAR_TOKEN`, add `sonar-project.properties`. |
| Secrets | **Betterleaks** via `secret-scan.yml` | Already the pipeline's scanner (Stage 6): same config, same pre-push hook. Drop-in for Gitleaks, by Gitleaks' original author. | — (Gitleaks is the fallback binary; GitHub push protection is an extra layer, free on public repos). |
| Dependencies (SCA) | **Syft → Grype** | Syft writes an SBOM of the lockfiles (kept as an artifact); Grype scans it. Blocks only on HIGH/CRITICAL **that have a fix** — every red build is actionable. Anchore, Apache-2.0. A static client sets `SYFT_JAVASCRIPT_INCLUDE_DEV_DEPENDENCIES: 'true'`: its bundle is built from devDependencies, which Syft skips by default. | **OSV-Scanner** if you want Google's OSV data and guided remediation; **dependency-review-action** if you have Code Security on private repos. |
| Dockerfile | **hadolint** + a check of the built image | De-facto Dockerfile linter; `.hadolint.yaml` raises DL3002 (`USER root`), DL3006 (untagged base) and DL3007 (`latest`) to errors. hadolint cannot see a Dockerfile with **no** `USER` (root by default), so CI also inspects the built image: root fails, a missing `HEALTHCHECK` warns (ECS and Kubernetes use their own health checks; DL3057 flags every build stage, so it is not used). | — |
| Container image | **Trivy** — two steps: `vuln` (fixable HIGH/CRITICAL) and `secret` (**any** severity) | House standard (`rules/docker.md`). Also finds **secrets baked into layers**, which a git-history scan cannot see. Gates *before* the push, so a failing image never reaches ECR. The secret scan is its own step because Trivy filters secrets by severity too, and most of its built-in secret rules are MEDIUM/LOW. | **Grype** on the image SBOM if you want one vulnerability engine for source and image (then keep Trivy, or another tool, for layer secrets). |
| Workflows | **actionlint + zizmor** | The deploy workflow holds an AWS role; template injection or a hijacked action there is a production compromise. zizmor catches injection, credential persistence, unpinned and impostor actions. | — |
| Updates | **Dependabot** with `cooldown` | Keeps the SHA pins current; the 7-day cooldown keeps freshly hijacked releases out of the PR queue (security updates are not delayed). | **Renovate** already in use — then enable `helpers:pinGitHubActionDigests`. |
| Deploy, ECS | **render + deploy task definition** (aws-actions) | One action serves both controllers: CODE_DEPLOY (the module library's `ecs` + `codedeploy`) → CodeDeploy blue/green; ECS controller (rolling, or native `BLUE_GREEN`) → UpdateService. | — |
| Deploy, Kubernetes | **Whatever the cluster already runs.** With a GitOps controller (**Argo CD or Flux** — the template is controller-agnostic: CI writes a digest into a Kustomize overlay, the controller syncs) | CI holds no cluster credentials. Every rollout and rollback is a commit; production promotion is a pull request on the GitOps repo. | **No controller:** a CI deploy (`helm upgrade --atomic` over OIDC → an EKS access entry scoped to the namespace) — simpler for one cluster and a small team; no template yet. Adding a controller is an infra decision (spec, G1), not a pipeline side effect. **Argo CD Image Updater / Flux image automation** if the controller should watch ECR instead of CI writing to Git. |
| Deploy, static | **S3 sync + CloudFront invalidation + smoke test, lagged prune** | House pattern (`rules/cicd.md`): content-hashed files first (immutable cache — decided **per file name**, so an unhashed `public/assets/logo.png` is never cached for a year), then the rest (`no-cache`), invalidate and wait, load the page and every script and stylesheet it references, and only then delete files older than the **previous** release (`_deploy/release-manifest.txt`) — so a page still cached in a browser keeps its scripts. Built in a job with no AWS credentials, on an exact Node version; the build output is scanned for secrets (Betterleaks) and refused if it carries source maps; the deploy job only ships the checksummed artifact. | — |
| Deploy, Lambda (zip) | **`update-function-code` → publish a version → invoke it → move the alias** (no alias: invoke, then publish), AWS CLI only | Same split build as the static target. The deploy is by hash (Lambda's `CodeSha256` against the zip that was built), the new version is invoked before the alias gives it traffic, and rollback is moving the alias back. Touches the code only; the rest of the function stays Terraform's. | The repo already deploys with **SAM, Serverless Framework or CDK** — keep it, in the same two-job shape: those tools also own the configuration, so they replace Terraform for that function, not this step. **CodeDeploy** for a gradual shift (canary + alarms) on the alias. |

**How the common "SonarQube → Gitleaks → Syft/Grype → build/push → Trivy → Argo CD" shape maps
here:** it is one valid shape, and each step went through the criteria above rather than being
copied. SonarQube needs a server, so it is opt-in. Secrets use Betterleaks, which the pipeline already
runs (Stage 6). Syft/Grype stayed for dependencies. Trivy moved **before** the push — scanning an image
already in ECR means a vulnerable image is in the registry, one deploy away from running. And the
deploy step is whatever the platform uses: ECS, a GitOps controller the cluster already has (Argo CD or
Flux), S3 + CloudFront, or a Lambda version.

### Supply-chain hardening built into the templates

- **Every `uses:` is pinned to a full commit SHA** (`# vX.Y.Z` alongside), every container image to a
  digest. In March 2026 attackers rewrote 76 of 77 `aquasecurity/trivy-action` tags to point at
  credential-stealing commits (CVE-2026-33634); only a SHA pin was immune. `trivy-action` is pinned to
  `v0.36.0`, an immutable release published after the incident.
- **The tool binaries are pinned too, not only the actions.** `trivy-action` v0.36.0 installs Trivy
  v0.70.0 by default — inside GHSA-mcj4-mphf-j9ff (HIGH, fixed in v0.71.1) — so every Trivy step sets
  `version: v0.76.2`. `zizmor-action` installs zizmor from lock files it ships, so the action and its
  `version:` move together (v0.9.0 could not install 1.33.1 and failed every run). `sbom-action` and
  `scan-action` pick a Syft and a Grype in their own code, so both are set explicitly — to the versions
  `verify.sh` runs, or the local baseline and CI could disagree. `tool-currency.py` reports all of
  them: the binary a step really installs, and whether the zizmor pairing can install.
- **A check that could not read a file fails.** zizmor skips a workflow it cannot parse with a warning
  and reports "no findings"; `strict-collection: true` (and `--strict-collection` in `verify.sh`) turns
  that into a failure.
- **`permissions: {}` at the top**, each job granted only what it uses; `persist-credentials: false`
  on every checkout.
- **No layer or dependency cache in release builds** — a cache any branch run could write must not
  end up in the artifact that ships (zizmor `cache-poisoning`). That includes the scanners' own: every
  Trivy step in a CD job sets `cache: false`, because the action otherwise restores the Trivy binary
  and DB from the Actions cache — which any default-branch CI run can write — inside the job that holds
  the production AWS role. zizmor does not flag this one.
- **Deploy by digest.** ECS or the GitOps controller run exactly the bytes Trivy passed; a tag cannot
  be moved underneath them.
- **OIDC only**, trust narrowed to one environment of one repo: `<sub prefix>:environment:<env>` (the
  two forms of the prefix: *What the infra repo must have*).

---

## Triggers and environments

| Event | App CI | App CD |
|---|---|---|
| PR opened / updated | ✅ all checks | — |
| push to `develop` / `staging` (i.e. a merged PR) | ✅ (full scan, no baseline) | → `develop` / `staging` |
| release tag `vX.Y.Z[-suffix]` | — | → `production`, only if the commit is on the release branch and its push runs of `app-ci.yml` + `secret-scan.yml` are green (and only for whoever the tag ruleset lets create the tag — below) |
| `workflow_dispatch` | — | → a **non-production** environment only |

CD triggers on `push`, which is what a merged PR is. Unlike `pull_request: closed`, the run's ref is
the real branch, so the environment's deployment-branch policy can actually enforce "only `staging`
deploys to staging".

**Build and deploy share one `release` job** in the container workflows (ECS, GitOps). The ECR URI
contains the account ID — a secret here — which GitHub strips from any job output, and an environment
with Required reviewers asks once *per job*. **The static and Lambda workflows split on purpose:** `build` (no
id-token, no environment — `npm ci` runs every dependency's install scripts, and none of them may be
able to mint the production OIDC token) hands a checksummed artifact to `deploy`, which runs only the
AWS CLI. Only `deploy` has the environment, so the approval is still asked once.

**What gates production — three things, each stopping something else.**

| Gate | Where it lives | Stops |
|---|---|---|
| The CD workflow's `setup` job | in the repo, at the tagged commit | a **mistake**: a tag that is not a release tag (`v1.2.3`, `v1.2.3-rc.1` — the trigger's `v*` glob also matches `vendor-fix`), a commit that is not on the release branch (`RELEASE_BRANCH`, default: the repo's default branch), a commit whose newest **push** run of a `REQUIRED_WORKFLOWS` workflow on that branch is not green (a pull request's run, or another branch's, does not count; it waits up to 30 minutes for one still running) |
| **Tag ruleset on `v*`** | repository settings | a **person**: a tag run uses the workflow file of the commit it points to, so whoever may create `v*` could tag a commit where the `setup` checks were deleted. The ruleset is who that can be |
| **`production` environment admits only `v*` tags** | repository settings | the same edit made on a branch: without it, any pushed branch whose workflow says `environment: production` gets the production role |

The two settings are **required before the production role exists**, not a later hardening step
(*GitHub setup*, steps 1 and 4). Required reviewers come on top where the plan has them.

**The GitHub plan decides which settings exist** (GitHub docs, *gated features: environments*). On a
**private** repo: Free has no environments and no rulesets — the kit's trust cannot work there, and
neither lock exists; Pro and Team have environments, deployment-branch policies and tag rulesets but
**no Required reviewers**; Enterprise Cloud has all of them. Public repos have everything on every
plan. `/app-cicd` → *State the GitHub plan* has the one fallback for a private repo on Free, and what
it gives up.

### Release model and hotfixes

The default branch (`main`) is the release branch: features merge into it through PRs, and a release
is a tag on a commit of it. `develop` / `staging` are deploy branches for their environments — fed
from `main` (fast-forward, or a PR), never a place where work lands first, so there is nothing to
merge back.

A **hotfix** is the same path, shorter: branch from the release tag (`git switch -c hotfix/x v1.4.2`),
PR into `main`, merge when its checks pass, tag `v1.4.3` on the merge commit. Production refuses a tag
that is not on `main`, so a fix shipped from a side branch would be lost on the next release — the
pipeline makes that impossible rather than relying on someone remembering to merge back.

When a scanner blocks the hotfix on something it did not introduce (a CVE published this morning in
a base image), the release is not blocked forever and the threshold is not lowered: accept that one
finding in `.grype.yaml` / `.trivyignore` with a reason, the owner, and an expiry of days, not months
(`exp:` in `.trivyignore` is enforced by Trivy). The entry is reviewed like code — `CODEOWNERS` covers
the ignore files.

**Re-running a deploy is safe.** If ECR already has the commit's image, it is reused and re-scanned
(the CVE database has moved on), not rebuilt — a re-run neither fails on an IMMUTABLE tag nor ships a
second build of the same SHA. Re-running an *older* release is a roll-forward, not a rollback: GitHub
allows re-runs for 30 days only, and the re-scan can block an image that has picked up CVEs since —
the rollback path is the command each run prints (see *Rollback*).

---

## Terraform → GitHub Environment

Terraform provisions; the pipeline only reads. Each GitHub **Environment** (`develop`, `staging`,
`production`) holds the values for that environment, copied from `terraform output` of the matching
infra environment. The right-hand column names the outputs of the house module library; an infra repo
with other modules has the same values under other names (`distribution_id`, `bucket`) — match by
meaning, and add a missing one as an output (the region included), never as a hand-typed value.

| Name | Kind | Target | From Terraform (module library, or its equivalent) |
|---|---|---|---|
| `AWS_ACCOUNT_ID` | **secret** | all | the environment's account (`rules/cicd.md`: never hard-coded) |
| `AWS_REGION` | variable | all | the environment's region |
| `AWS_DEPLOY_ROLE_NAME` | variable | all | `aws_oidc_with_github_actions` → `iam_role_name` |
| `ECR_REPOSITORY` | variable | ecs, gitops | `ecr_private_registry` → the repository name: `repository_url` after the registry host (`regex("^[^/]+/(.+)$", …)[0]` — the module has no name output) |
| `ECS_CLUSTER` | variable | ecs | `ecs_cluster` name |
| `ECS_SERVICE` | variable | ecs | `ecs` → `service_name` |
| `ECS_TASK_FAMILY` | variable | ecs | `ecs` → `task_definition_family` |
| `CONTAINER_NAME` / `CONTAINER_PORT` | variable | ecs | `ecs` inputs `container_names[0]` / `container_port` |
| `APP_SECRETS_ARN` | **secret** (it embeds the account ID) | ecs, when `deploy/ecs/<env>.secrets` exists | `ecs` → `app_secrets_arn` (`create_app_secret = true`) |
| `APPSPEC_S3_URI` | variable, optional | ecs, only where `rds_rotation_rollout` (`codedeploy_s3_appspec`) is deployed | `s3://<codedeploy s3_bucket_name>/<the codedeploy_targets[].s3_key>` — e.g. `appspec-rotation-latest.yaml` |
| `DEPLOY_WAIT_MINUTES` | variable, optional | ecs | default 30 — raise it when the CodeDeploy config shifts traffic slowly (Linear/Canary + bake time); keep it under the job's 90-minute timeout |
| `SMOKE_URL` | variable, optional | ecs, lambda | a cheap endpoint that touches the app's own dependencies (database, cache), checked after the deploy completes. lambda: the public URL, so the path callers take (function URL, CloudFront) is checked too |
| `DEPLOY_NOTIFY_TOPIC` | variable, optional | ecs, static, lambda | the **name** of the `chatbot_slack` module's SNS topic (last segment of `chatbot_sns_topic_arn` — the ARN carries the account ID) |
| `CODEDEPLOY_APPLICATION` | variable | ecs (CODE_DEPLOY) | `codedeploy` input `app_name` (the module has no name output) |
| `CODEDEPLOY_DEPLOYMENT_GROUP` | variable | ecs (CODE_DEPLOY) | `"<app_name>-dg"` |
| `GITOPS_REPO` | variable | gitops | `owner/name` of the GitOps repo — a different one for production (*GitHub setup* step 7) |
| `GITOPS_KUSTOMIZATION` | variable | gitops | e.g. `apps/<app>/overlays/<env>/kustomization.yaml` |
| `GITOPS_IMAGE_NAME` | variable | gitops | the `images[].name` that file uses for this app |
| `GITOPS_APP_CLIENT_ID` / `GITOPS_APP_PRIVATE_KEY` | variable / **secret** | gitops | per environment: the non-production App (Contents: write) in develop/staging, the production App (Contents + Pull requests: write) in production — each installed on its own GitOps repo only (*GitHub setup* step 7) |
| `S3_BUCKET` | variable | static | `s3_frontend` → `bucket_name` |
| `CLOUDFRONT_DISTRIBUTION_ID` | variable | static | `s3_frontend` / `cloudfront` → `cloudfront_distribution_id` |
| `SITE_URL` / `SMOKE_TEST` | variable, optional | static | the public URL the smoke test loads (default: the distribution's domain) / `false` only for a site the runner cannot reach at all (IP allow-list) — record why in `docs/cicd-decisions.md` |
| `SMOKE_EXPECT_STATUS` | variable, optional | static, lambda | for a site or `SMOKE_URL` behind a gate: what a visitor without credentials gets (`401`, `403`). The deploy then fails if the gate is open. Default `200` |
| `SMOKE_BASIC_AUTH` | **secret**, optional | static | `user:password` for a Basic-auth gate — the smoke test then also checks the page behind it. Sent over https only, never across a redirect |
| `LAMBDA_FUNCTION_NAME` | variable | lambda | the function's name |
| `LAMBDA_ALIAS` | variable, optional | lambda | the alias the callers use (*Lambda* below); unset = they run `$LATEST` |
| `SONAR_HOST_URL` / `SONAR_TOKEN` | repo variable / secret | optional | your SonarQube server |

Every CD run first checks these are non-empty and names the missing ones, and the ECS workflow then
reads the service's deployment controller and requires the CodeDeploy names when it is CODE_DEPLOY —
a typo fails in seconds with a readable message, before anything is built or pushed.

### What the infra repo must have

- **One OIDC role per environment** — `aws_oidc_with_github_actions` with
  `subject_claims = ["<sub prefix>:environment:<env>"]`. **GitHub issues the prefix in two forms**, and
  the trust has to use the one this repo gets:

  | Repository on github.com | `<sub prefix>` |
  |---|---|
  | created before 2026-07-15 and not renamed, transferred or opted in since | `repo:<org>/<repo>` |
  | created, renamed or transferred after that date, or opted in | `repo:<org>@<org-id>/<repo>@<repo-id>` |

  Ask GitHub, never derive it: `gh api repos/<org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix`.
  Renaming or transferring an old repo changes its prefix, so its deploys stop until the trust is
  updated — list both forms in `subject_claims` for the move, then drop the old one.
  The module is fail-closed: the claims
  are required and exact (no `*`, `StringEquals`), and the role carries no permissions until you
  attach the least-privilege policy below to `iam_role_name`. Leave
  `attach_default_permissions_policy` at `false`; `true` is a lab-only `Resource: "*"` policy over
  ECR, ECS, CodeDeploy, S3 and CloudFront.
- **ECR** — `image_tag_mutability = "IMMUTABLE"` (the pipeline pushes the full-SHA tag only and
  deploys by digest). For continuous re-scanning of what is already in ECR as new CVEs are published,
  enable ECR **enhanced scanning** (Amazon Inspector) — priced per image scanned.
- **ECS service** — `lifecycle { ignore_changes = [task_definition] }` (the module library's `ecs`
  already has it). The workflow starts from the family's newest revision, so a Terraform change to
  sizing, roles or logging is carried into the next deploy; the image and the runtime config are the
  pipeline's (next section).
- **Deploy roles created narrowed, in the first apply** — list the app repos in the spec (§8.2) and
  `/iac-implement` writes the roles above at G3, so onboarding needs no second infra change —
  plus the `app_deploy_contract` output (every non-sensitive variable of the table above, per repo),
  which *GitHub setup* step 2 loads in one command.
- **Alarm-based rollback (recommended for production)** — by default the `codedeploy` module rolls
  back on `DEPLOYMENT_FAILURE` only. Pass it `alarm_names` (the service's target-group 5xx and
  unhealthy-host alarms, at most 10) and CodeDeploy also rolls back when one of them fires
  (`DEPLOYMENT_STOP_ON_ALARM`); raise `termination_wait_time_in_minutes` (default 1, typically 10–15)
  so the old task set — and the alarm watch — lasts long enough for an alarm to fire. The pipeline's
  `SMOKE_URL` check only reports after the fact; the alarm undoes the release.
- **Static front end with client-side routing** — call `s3_frontend` with `routing_mode = "spa"`
  (`"nextjs"` for a Next.js static export) **and `spa_mode = false`**. The router function serves the
  routes; `spa_mode = true` (the module default) would also answer a *missing* asset with
  `index.html` and a 200, so `/assets/app.<hash>.js` reaches the browser as an HTML page. The deploy's
  smoke test catches that at release time, but not for a cached page between releases. Keep
  `spa_mode = true` only for routes whose last segment contains a dot (`/users/jane.doe`), which the
  SPA router leaves alone.

### Lambda

- **Terraform creates the function, the pipeline replaces its code.** Create it with a placeholder zip
  and tell Terraform to leave the code alone, or its next apply puts the placeholder back:

  ```hcl
  resource "aws_lambda_function" "api" {
    # …role, handler, runtime, memory, environment…
    architectures = ["arm64"] # = ARCHITECTURE in app-cd-lambda.yml
    filename      = "${path.module}/placeholder.zip"
    lifecycle {
      ignore_changes = [filename, source_code_hash, s3_bucket, s3_key, s3_object_version]
    }
  }

  resource "aws_lambda_alias" "live" {
    name             = "live"
    function_name    = aws_lambda_function.api.function_name
    function_version = "$LATEST" # the first deploy moves it to a version
    lifecycle {
      ignore_changes = [function_version, routing_config]
    }
  }
  ```

- **Point the callers at the alias** — the function URL (`qualifier = "live"`), the API Gateway
  integration, the event source mapping — and set `LAMBDA_ALIAS=live`. A release is then atomic: a
  version that fails its smoke test never gets traffic, and rollback takes a second. With callers on
  `$LATEST` the upload itself is the release, and the smoke test can only report it; the version is
  published after that test, so a version that exists is one that passed.
- **Configuration is part of a version.** An environment variable or memory change made by Terraform
  reaches the alias with the next deploy, not at apply.
- **A value the code reads once at start** (an SSM parameter, a secret) is not re-read when it changes:
  running instances keep the old one, and deploying the same code again changes nothing. Keep a variable
  for this in Terraform (`CONFIG_REVISION = "2"`) and raise it: the apply starts fresh instances; with an
  alias, then re-run the last deploy, which publishes a version with the new configuration.
- **Limits:** 50 MB for the zip (direct upload), 250 MB unzipped. A larger zip goes through a versioned S3
  bucket (`update-function-code --s3-bucket --s3-key`, plus `s3:PutObject` on it) — a change to the
  template, not a setting. Every deploy keeps a version; prune old ones now and then
  (`lambda:DeleteFunction` on a version — an operator's job, not the deploy role's).

### Runtime config and secrets (ECS)

The house `ecs` module registers its bootstrap revision with **empty** `environment` and `secrets` and
has no input for them; its README leaves that wiring to the pipeline. The kit's answer is two committed
files per environment, applied to the container on every deploy:

```
deploy/ecs/develop.env        # plain configuration — in Git, reviewed like code
LOG_LEVEL=info
API_BASE_URL=https://api.dev.example.com

deploy/ecs/develop.secrets    # NAME=<key of the app secret> — never a value, never an ARN
DB_PASSWORD=db_password
JWT_SECRET=jwt_secret
```

- **Authoritative when either file exists:** the container gets exactly what they list. A key removed
  from the file leaves the next revision; a Terraform re-registration (new sizing) cannot drop them.
  Neither file → the newest revision's environment and secrets are kept, with a warning.
- **Secrets stay in Secrets Manager.** Each `.secrets` line becomes
  `valueFrom = <APP_SECRETS_ARN>:<key>::`, resolved by ECS at task start. The values are populated
  out-of-band (module README → *Secrets*) **before** the first deploy — a missing key stops the task.
  The pipeline never reads a value.
- **A key is lowercase `snake_case`** (`db_password`, the `ecs` module's own convention). The
  secret scan reads `DB_PASSWORD=db_password` as a password assignment; `.gitleaks.toml` lets that
  line through only in `deploy/ecs/*.secrets` and only for a key of that shape, so a real value
  pasted into the file is still reported. The deploy enforces the same shape — anything else fails
  before it reaches the scan's blind side. A repo installed before this rule keeps an older
  `.gitleaks.toml`: re-run `/app-cicd` (or `/secret-scan --setup`) to refresh it.
- A value still `TODO(app-cicd)`, a key in another shape, a duplicate name, a name in both files, or
  secrets with no `APP_SECRETS_ARN` fails the deploy before anything is registered.
- Changing a secret's **value** needs a new deployment (ECS reads secrets at task start); a rollback
  to an older revision reads the **current** value — keep secret changes additive.

### Database migrations (ECS)

Set `MIGRATE_COMMAND` in `app-cd-ecs.yml` (a JSON array, e.g. `["npm","run","migrate"]`) and the
release runs it **before** the deploy, as a one-off task of the new revision: same image, environment
and secrets, on the service's own subnets, security groups and capacity providers. Exit 0 → the deploy
proceeds; anything else, a task that never started, or `MIGRATE_TIMEOUT_MINUTES` exceeded → the
release stops with nothing deployed, and the step prints the CloudWatch log stream. Only the
application container's exit code counts — a sidecar stopped by ECS reports 137/143 regardless.

**Migrations must be expand-only.** During a blue/green shift the old revision still serves traffic,
and any rollback — CodeDeploy's automatic one, or the command in the summary — returns to the old code
on the **new** schema. So a release only adds (a nullable column, a table, an index created
concurrently); renaming or dropping happens in a later release, once no running revision reads the
old shape (expand → migrate data → contract). A migration that cannot be written that way is a
maintenance-window change, not a pipeline deploy.

The migration revision is registered by the step itself; the deploy registers its own, identical
revision from the same file a moment later.

### IAM — least privilege per target

```hcl
# environments/<env>/github-deploy.tf (infra repo) — ecs target shown
data "aws_iam_policy_document" "github_deploy" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action has no resource-level permissions
  }
  statement {
    sid = "EcrPushPull"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:CompleteLayerUpload",
      "ecr:DescribeImages", "ecr:GetDownloadUrlForLayer", "ecr:InitiateLayerUpload",
      "ecr:PutImage", "ecr:UploadLayerPart",
    ]
    resources = [module.ecr_api.repository_arn]
  }
  statement {
    sid       = "EcsTaskDefinitions"
    actions   = ["ecs:DescribeTaskDefinition", "ecs:RegisterTaskDefinition", "ecs:TagResource"]
    resources = ["*"] # Describe/Register have no resource-level permissions; TagResource keeps
                      # Terraform's tags on the revisions CI registers (--include TAGS)
  }
  statement {
    sid       = "EcsService"
    actions   = ["ecs:DescribeServices", "ecs:UpdateService"]
    resources = ["arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:service/${module.ecs_cluster.cluster_name}/${module.ecs_api.service_name}"]
  }
  statement {
    sid       = "PassTaskRoles"
    actions   = ["iam:PassRole"]
    resources = [module.ecs_api.ecs_task_role_arn, module.ecs_api.ecs_task_execution_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
  # local.codedeploy_app = the app_name passed to the codedeploy module: it names the application
  # "<app_name>" and the group "<app_name>-dg", and exports neither name.
  statement { # CODE_DEPLOY controller only — this app's application and deployment group, nothing else
    sid = "CodeDeploy"
    actions = [
      "codedeploy:CreateDeployment", "codedeploy:GetApplicationRevision", "codedeploy:GetDeployment",
      "codedeploy:GetDeploymentGroup", "codedeploy:RegisterApplicationRevision",
    ]
    resources = [
      "arn:aws:codedeploy:${var.region}:${data.aws_caller_identity.current.account_id}:application:${local.codedeploy_app}",
      "arn:aws:codedeploy:${var.region}:${data.aws_caller_identity.current.account_id}:deploymentgroup:${local.codedeploy_app}/${local.codedeploy_app}-dg",
    ]
  }
  statement { # CODE_DEPLOY controller only
    sid       = "CodeDeployConfig"
    actions   = ["codedeploy:GetDeploymentConfig"]
    resources = ["arn:aws:codedeploy:${var.region}:${data.aws_caller_identity.current.account_id}:deploymentconfig:*"]
  }
  # Only with MIGRATE_COMMAND — the one-off migration task, in this cluster only:
  # statement {
  #   sid       = "MigrationTask"
  #   actions   = ["ecs:RunTask"]
  #   resources = ["arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:task-definition/${module.ecs_api.task_definition_family}:*"]
  #   condition {
  #     test     = "ArnEquals"
  #     variable = "ecs:cluster"
  #     values   = [module.ecs_cluster.cluster_arn]
  #   }
  # }
  # statement {
  #   sid       = "MigrationTaskStatus"
  #   actions   = ["ecs:DescribeTasks", "ecs:StopTask"]
  #   resources = ["arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:task/${module.ecs_cluster.cluster_name}/*"]
  # }
  # Only with DEPLOY_NOTIFY_TOPIC:
  # statement {
  #   sid       = "DeployNotification"
  #   actions   = ["sns:Publish"]
  #   resources = [module.chatbot_slack.chatbot_sns_topic_arn]
  # }
  # Only where rds_rotation_rollout (codedeploy_s3_appspec) is deployed — the stable AppSpec key.
  # Keep the codedeploy module's appspec_retention_days at null (its default): a number expires this
  # key that many days after the last release, and the next rotation then has nothing to roll out.
  # statement {
  #   sid       = "RotationAppSpec"
  #   actions   = ["s3:PutObject"]
  #   resources = ["arn:aws:s3:::${module.codedeploy_api.s3_bucket_name}/appspec-rotation-latest.yaml"]
  # }
}
```

- **gitops**: `EcrAuth` + `EcrPushPull` only. The cluster pulls from ECR with its node/pod role; CI
  never gets cluster credentials.
- **static**: `s3:ListBucket` on the bucket, `s3:GetObject` + `s3:PutObject` + `s3:DeleteObject` on
  `bucket/*` (GetObject reads the release manifest), `cloudfront:CreateInvalidation` +
  `cloudfront:GetInvalidation` on the distribution ARN, and `cloudfront:GetDistribution` when `SITE_URL`
  is not set (the smoke test then reads the distribution's domain); `sns:Publish` on the topic with
  `DEPLOY_NOTIFY_TOPIC`. **Do not add CloudFront KeyValueStore write access lightly:** IAM grants it per
  store, never per key, and a CloudFront Function can use only one store — so if the function that reads
  a route list also reads the site's password hash from that store, a role that may update routes may
  replace the password. Keep such writes in the infra repo; serve new routes through the SPA fallback.
- **lambda** — one function, qualified and unqualified (a policy on the plain ARN does not cover a call
  that names a version or alias):

  ```hcl
  statement {
    sid = "DeployFunctionCode"
    actions = [
      "lambda:GetFunction", "lambda:GetFunctionConfiguration", # the checks and the waiters
      "lambda:UpdateFunctionCode", "lambda:PublishVersion",
      "lambda:InvokeFunction",                                 # only with deploy/lambda/smoke-event.json
      "lambda:GetAlias", "lambda:UpdateAlias",                 # only with LAMBDA_ALIAS
      "lambda:ListVersionsByFunction",                         # only without it: finds the version to go back to
    ]
    resources = [aws_lambda_function.api.arn, "${aws_lambda_function.api.arn}:*"]
  }
  ```

  No `lambda:UpdateFunctionConfiguration`, no `iam:PassRole`: the pipeline cannot change what the
  function may do.

Validate the policy with `aws accessanalyzer validate-policy` (`rules/terraform.md`).

---

## GitHub setup (once per repo — the human runs these)

**For production, steps 1 and 4 come first** — before the production role is applied and before its
variables are set. Until both locks are in place, anyone who can push can reach that role.

```bash
REPO=<org>/<repo>; ENV=develop; TFDIR=<infra-repo>/environments/<env-dir>

# 0. The `sub` prefix the role's trust must name (two forms exist — What the infra repo must have)
gh api "repos/$REPO/actions/oidc/customization/sub" --jq .sub_claim_prefix

# 1. Environment + who may deploy to it
gh api -X PUT "repos/$REPO/environments/$ENV" \
  -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
gh api -X POST "repos/$REPO/environments/$ENV/deployment-branch-policies" -f name=develop -f type=branch
#    production: -f name='v*' -f type=tag — and nothing else: no branch. Required reviewers + "Prevent self-review" in the UI where the
#    plan has them (private repo: Enterprise Cloud). Check what you got — an empty list means no approval:
gh api "repos/$REPO/environments/production" --jq '[.protection_rules[].type]'

# 2. Variables — from the infra repo's `app_deploy_contract` output (/iac-implement writes it for every
#    app repo in spec §8.2: one map of NON-sensitive values per repo). Two halves, because they often
#    belong to two people: someone with state access exports, a repo admin imports.
terraform -chdir="$TFDIR" output -json app_deploy_contract \
  | jq -r --arg r "$REPO" '.[$r] // error("no contract for \($r) in this environment") | to_entries[]
                           | select(.value != null and .value != "") | "\(.key)=\(.value)"' > "contract-$ENV.env"
gh variable set --repo "$REPO" --env "$ENV" --env-file "contract-$ENV.env" && rm "contract-$ENV.env"

# 3. Secrets — values that embed the account ID
gh secret set AWS_ACCOUNT_ID --repo "$REPO" --env "$ENV" --body "$(aws sts get-caller-identity --query Account --output text)"
gh secret set APP_SECRETS_ARN --repo "$REPO" --env "$ENV" --body "$(terraform -chdir="$TFDIR" output -raw <app>_secrets_arn)"   # ecs with .secrets
```

Without the contract output (an infra repo older than §8.2), set each variable of the table above by
hand: `gh variable set <NAME> --repo "$REPO" --env "$ENV" --body "$(terraform -chdir="$TFDIR" output -raw <output>)"`.

**When the contract changes** — an output renamed, a new environment, a lab torn down and applied
again (new bucket suffix, new distribution ID) — re-run steps 2–3 for that environment. They
overwrite, so running them again is always safe; a stale value fails the next deploy's first step
with the variable's name, not halfway through.

4. **Tag ruleset — required for production.** Settings → Rules → new *tag* ruleset on `v*`, enforcement
   *Active*: restrict creation, update and deletion to release managers. A release tag is a production
   deploy, and the workflow's own checks run from the tagged commit — this ruleset is what decides who
   can release. Check it: `gh api "repos/$REPO/rulesets" --jq '[.[] | select(.target == "tag") | "\(.name): \(.enforcement)"]'`
5. **Branch protection / ruleset** on `develop`, `staging`, `main`: require a PR, **require review from
   Code Owners** (`.github/CODEOWNERS` — Pro/Team and up on private repos), require the checks
   of the jobs this repo actually runs (each must have run once before GitHub lists it). With the
   kit defaults: `build / test`, `sast (semgrep)`, `dependencies (syft + grype)`,
   `container (hadolint, build, trivy)` *(server)*, `workflow-lint (actionlint + zizmor)`,
   `secret-scan`. A tool replaced in `docs/cicd-decisions.md` brings its own job name.
6. **Actions settings** — workflow permissions *Read repository contents*; require approval for
   workflows from fork PRs.
7. **GitOps target** — production must be out of reach of the non-production credential. A
   develop or staging run commits straight to its GitOps branch; if the same App could also write
   where the production controller syncs, any non-production job — or a dependency running in one —
   could change production without the PR that is supposed to be the rollout. So:
   - **two GitOps repos** — one for develop/staging, one for production — and set `GITOPS_REPO` in
     each GitHub Environment (environment variables override repository ones);
   - **two GitHub Apps**, each installed on its own GitOps repo only: the non-production App
     (Contents: write) in the `develop`/`staging` environments, the production App (Contents +
     Pull requests: write — it pushes a branch and opens the PR) in `production` only;
   - on the production GitOps repo, a ruleset on the default branch requiring a pull request with an
     approving review, and nobody in its bypass list. Check it — an empty list means a direct push
     still lands:
     `gh api repos/<org>/<prod-gitops-repo>/rules/branches/main --jq '[.[].type]'` must contain
     `pull_request` (rulesets on a private repo need Pro/Team or above).

   Then point each cluster's existing controller at its overlay — `argocd-application.example.yaml`
   for Argo CD, `flux-kustomization.example.yaml` for Flux.

---

## Severity policy and how to accept a risk

| Gate | Blocks on | Accept a finding |
|---|---|---|
| Semgrep | ERROR severity; on a PR only new findings | `// nosemgrep: <rule-id> — <reason>` on the line; `.semgrepignore` for generated code |
| Grype | HIGH/CRITICAL with a fix available | `.grype.yaml` `ignore:` entry with reason, owner, revisit date |
| Trivy | HIGH/CRITICAL with a fix; any secret in a layer | `.trivyignore` (`CVE-… exp:2027-02-23` — the expiry is enforced by Trivy) |
| hadolint | `error` level | `# hadolint ignore=DLxxxx` on the instruction |
| zizmor | medium and above | `# zizmor: ignore[<audit>]` on the line, with the reason |

A finding that cannot be fixed **today** is accepted with an expiry, not by lowering a threshold.
Medium/Low findings are visible (step summary, Security tab on public repos) but never block.

**Where findings show up.** Public repo: the Security tab (SARIF) plus the run page. Private repo
without GitHub Code Security: the SARIF uploads are skipped (not failed), and findings are in the
job's step summary and log — same reasoning as `iac-scan.yml`.

---

## Rollback

| Target | How |
|---|---|
| ECS | Run the command the deploy's summary prints: it redeploys the **previous task definition** — the previous image and task settings, no rebuild, no re-scan. It does **not** restore what lives outside them: secrets resolve to their current value, and a migration that ran stays applied (hence expand-only). CODE_DEPLOY: `stop-deployment --auto-rollback-enabled` while in progress, `create-deployment` with the previous revision after it completed. ECS controller: `update-service --task-definition <family:revision>`. A human runs it with an **operator role** for that environment (`ecs:UpdateService`, `codedeploy:CreateDeployment`/`StopDeployment`, `iam:PassRole` on the task roles) — the deploy role trusts only this workflow. Re-running an older run / tagging a known-good commit is a roll-forward (≤ 30 days, re-scanned). |
| GitOps | `git revert` the deploy commit in the GitOps repo (production: revert the merged PR). Never roll back by hand in the cluster — the controller reconciles it back to Git (Argo CD self-heal, Flux drift correction). |
| Static | Re-run only the **`deploy` job** of the previous release's App CD run: it ships that run's own build artifact again — no rebuild, no new dependencies — while the artifact is kept (30 days). The previous release's files are still in the bucket (the prune keeps one release back). The `s3_frontend` bucket is versioned, so objects can also be restored from S3 for 30 days. |
| Lambda | With an alias: run the `update-alias` command the deploy's summary prints — immediate, nothing is uploaded. A human runs it with an operator role (`lambda:UpdateAlias`). Without one: run the commands the summary prints — they download the code of the previous version, check its hash and upload it (`lambda:GetFunction`, `lambda:UpdateFunctionCode`), for as long as that version exists; re-running only the **`deploy` job** of the previous release does the same within 30 days. With an alias the version's configuration goes back too; without one only the code. Data and secrets never do. |

---

## Troubleshooting

| Symptom | Cause → fix |
|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The role's trust `sub` is not the one this repo issues. Compare it with `gh api repos/<org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix` + `:environment:<env>` — a repo created, renamed or transferred after 2026-07-15 has `@<id>` after the org and the repo name. Then the environment name's spelling and case; the job must declare `environment:`. |
| `is missing: ECS_SERVICE …` in the first step | The GitHub Environment lacks that variable — or the variable was created at repo level with a different name. |
| CD waits forever for approval on `develop` | Required reviewers were set on a non-production environment. |
| Production deploy never starts after tagging | The `production` environment's deployment policy does not allow tag `v*`. |
| `is not a release tag` | The tag matched the trigger's `v*` glob but is not `vMAJOR.MINOR.PATCH[-suffix]` — nothing was deployed. |
| `is not on main (compare: diverged/ahead)` | The tag points at a commit that was never merged to the release branch. Tag the merge commit. |
| `the last <workflow> run for <sha> on main ended '…'` | App CI or the secret scan failed or was cancelled for that commit. A cancelled or flaky run: re-run it from the Actions tab, then re-run the CD run. A real failure: fix, merge, and tag the new commit. |
| `<workflow> never ran for a push of <sha> to main` | The tag is on a commit that was never the tip of a push — with a merge commit, tag that one, not the branch's last commit — or the workflow does not list the release branch in its `on.push.branches`. |
| `lists secrets, but … no valid APP_SECRETS_ARN` | Add the Environment **secret** `APP_SECRETS_ARN` (`ecs` → `app_secrets_arn`). |
| Task stops at start: `ResourceInitializationError … secret` | A key in `deploy/ecs/<env>.secrets` is missing from the app secret's JSON — populate it (module README → *Secrets*). |
| Static smoke test: `answered 401 without credentials, expected 200` | The site has a gate: set `SMOKE_EXPECT_STATUS=401` and, for Basic auth, the secret `SMOKE_BASIC_AUTH`. |
| Static smoke test: `answered 200 without credentials, expected 401` | The gate is open. If this release did that, roll it back. |
| `N of M scripts have no recognisable hash` | The bundler names files by hash alone (Nuxt): set `IMMUTABLE_DIR` to the directory it writes, and `NO_CACHE_PATHS` to what inside it keeps its name. |
| Visitors keep the old version for days (Nuxt) | `_nuxt/builds/latest.json` was cached as immutable — `NO_CACHE_PATHS: _nuxt/builds`. Browsers that already hold it keep it until it expires. |
| Lambda: `runs on x86_64, this package is built for arm64` | `ARCHITECTURE` does not match the function — set it, and build native modules on that architecture. |
| Lambda: `CodeSHA256 (…) is different from current CodeSHA256` | Something else updated the function between the upload and the publish — a manual deploy, or a Terraform apply that does not ignore the code. Find it, then re-run the job. |
| Lambda: `<version> failed: Runtime.ImportModuleError` | The package misses a module, or the handler path is wrong. With an alias nothing was released; `$LATEST failed` means there is none and the code is live — roll back as the summary says. |
| Lambda: `could not list the versions` | No alias, and the deploy role lacks `lambda:ListVersionsByFunction` (*IAM*). Nothing was changed. |
| `env-file-committed` in the secret scan | A `.env.<mode>` file is in the history. Public build values belong in `deploy/static/<env>.env`; real ones: rotate, then clean the history (`../secret-scan/README.md`). |
| Static smoke test: `/assets/x.js → 200 text/html` | The page references a file the deploy did not upload — the SPA fallback answered with `index.html`. Check `BUILD_DIR` / the framework's asset path. Nothing was pruned. |
| `… was pushed by another run meanwhile` | Two environments built the same commit at once. Re-run the job: it reuses that image and re-scans it. |
| `ImageTagAlreadyExistsException` | Should not happen (existing images are reused, the race above is caught); if it does, someone pushed that tag outside the pipeline. |
| `uses the CODE_DEPLOY controller: set CODEDEPLOY_…` | The service is CodeDeploy-controlled; add both CodeDeploy variables to that environment. |
| Deploy step fails on the wait while CodeDeploy is still shifting | Raise `DEPLOY_WAIT_MINUTES` to cover the deployment config's traffic shift + bake time. |
| `migration failed (exit N …) — nothing deployed` | The migration task exited non-zero; its CloudWatch stream is in the message. Fix the migration and release again — nothing was deployed. |
| `the migration task could not start` / `exit none; CannotPullContainerError` | The task could not start in the service's subnets (no route to ECR, no ENI capacity) or the image could not be pulled — the same failure the deploy would have hit. |
| `task family … runs on ARM64, but this workflow builds linux/amd64` | Set `PLATFORM: linux/arm64` in `app-cd-ecs.yml` and run the release job on an arm64 runner. |
| `the final stage runs as root` | The Dockerfile's last stage has no non-root `USER` (rules/docker.md). |
| `source maps in the build output` | Turn source maps off for the production build, or upload them to the error tracker and delete them inside the build block. |
| `a secret is in the build output` | The bundler inlined a value it should not have (an env var, a key in a dependency) — remove it, and rotate it: anything in a build is public. |
| Trivy red on the first run, nobody changed anything | The base image aged; new CVEs were published. Bump the base image (`docker` Dependabot entry does this weekly). |
| `workflow-lint`: `fatal: no audit was performed … failed to load` | zizmor could not parse that workflow or Dependabot file. Fix its YAML — the message has the line. |
| `workflow-lint` fails "Unknown version …; was it released after this action?" | zizmor-action has no lock for the `version:` it was given — bump the action, or set a version it ships (`tool-currency.py` flags the pairing). |
| Semgrep `--baseline-commit` error on a PR | Shallow checkout — the `sast` job must keep `fetch-depth: 0`. |
| A required check never reports | A path filter was added to the workflow. Remove it (see the comment at the top of `app-ci.yml`). |

## Not covered yet — next steps when you need them

**The release gate outside the tagged commit.** Even with both locks, a release manager could tag a
commit with an edited workflow. To rule that out too, move `setup` and the deploy job into a reusable
workflow called at the release branch (`uses: <org>/<repo>/.github/workflows/deploy.yml@main`), and add
the claim that names it to the production role's trust: AWS STS accepts GitHub's `job_workflow_ref` as a
condition key next to `sub`. The house OIDC module has no input for it yet.

A CodeDeploy `AfterAllowTestTraffic` hook (a Lambda that exercises the green tasks through the
`codedeploy` module's test listener before production traffic moves), deploy notifications for the
GitOps target from the controller itself (Argo CD notifications, Flux alerts — CI only commits the
digest), image signing and SLSA provenance (`actions/attest-build-provenance` needs a public repo or GitHub
Enterprise Cloud; cosign with an AWS KMS key otherwise), DAST against staging, and promoting one
digest across accounts instead of building per environment. Each is a deliberate addition, not a
default.
