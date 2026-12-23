---
globs:
  - '**/.github/workflows/*.yml'
  - '**/.github/workflows/*.yaml'
  - '**/.github/**/*.yml'
  - '**/.github/**/*.yaml'
---
# CI/CD Rules (GitHub Actions)

## Authentication
- Always use OIDC for AWS authentication — never long-lived access keys
- Use `aws-actions/configure-aws-credentials@v4` with `role-to-assume`
- Store `AWS_ACCOUNT_ID` in GitHub Environment Secrets (encrypted)
- Store `AWS_REGION` in GitHub Environment Variables (plain text)

## Trigger Strategy
- PR opened/synchronize/reopened → CI only (code quality checks)
- PR merged to target branch → CD to matching environment — trigger on `push` to that branch (a
  merge is a push), so the run's ref is the real branch and the environment's deployment-branch
  policy can enforce it; `pull_request: closed` runs on the PR ref instead
- Tag push (`v*`) → production deployment only
- `workflow_dispatch` → manual deployment for non-production only
- Skip CI when PR closed without merge: `github.event.pull_request.merged == true`

## Environment Strategy
- Use GitHub Environments: `develop`, `demo`, `staging`, `production`
- PREFIX-based naming for resources: `dev-`, `demo-`, `stg-`, `prod-`
- Each environment can have different AWS accounts/regions
- Add protection rules (approvals) for staging and production

## Job Structure
- Separate CI and CD into distinct jobs with proper `if` conditions
- CI → Setup (determine environment) → Build → Deploy
- Use `needs:` to chain job dependencies
- Use `outputs:` to pass variables between jobs

## Concurrency
- CI jobs: `cancel-in-progress: true` (safe to cancel when new code pushed) — for PR runs. A workflow a
  release gate reads (App CI, secret scan) uses `${{ github.event_name == 'pull_request' }}`: a
  cancelled run on a merged commit leaves that commit with no green run, so it can never be released
- Deploy jobs: `cancel-in-progress: false` (prevent incomplete deployments)
- Group by: `ci-${{ github.ref }}` for CI, `deploy-${{ github.workflow }}-<environment>` for CD — per
  workflow, so a repo's second CD workflow never replaces this one's pending deploy

## Security
- Pin action versions. A version tag (`actions/checkout@v4`) is the **minimum** (dev/lab repos); for
  **production-facing repos, pin third-party actions to a full commit SHA** (with a `# v4` trailing
  comment) and enable Dependabot for `github-actions` — a tag is mutable, so SHA-pinning is the real
  supply-chain control (aligns with `security.md`). Reviewers: treat tag-pinning in a disposable lab
  as an accepted choice, not a finding.
- Never expose secrets in logs or echo statements
- Use `secrets.AWS_ACCOUNT_ID` — never hardcode account IDs
- Set `permissions: id-token: write, contents: read` for OIDC
- A security check that could not read a file fails: zizmor runs with `strict-collection` — by default
  it skips a workflow it cannot parse and reports no findings

## Docker
- Cache layers in CI (`docker/build-push-action` with `cache-from/cache-to: type=gha`). **Never in a
  release build**: a cache any branch run could have written must not end up in the image that ships
  (zizmor `cache-poisoning`)
- Tag images with the **full** commit SHA (`$GITHUB_SHA`) and **deploy by digest** — the platform then
  runs exactly the bytes that were scanned. Not a short SHA: a pipeline that reuses an image already
  pushed for its commit trusts the tag, and two commits sharing a 7-character prefix would make one
  release ship the other's image
- **Scan before push**: build with `load: true`, scan the local image (Trivy is the house default,
  `docker.md`), push only if it passes — a failing image never reaches the registry
- Check non-root on the **built image** (`docker image inspect -f '{{.Config.User}}'`), not only with
  hadolint: DL3002 sees an explicit `USER root`, never a Dockerfile with no `USER` at all
- **No Actions cache in a job that holds cloud credentials** — that includes the scanners' own caches
  (`trivy-action` restores its binary and DB from the cache unless `cache: false`). Pin the scanner
  *binary* too, not only the action: an action's default tool version can sit inside an advisory
- No `latest` on an IMMUTABLE ECR repository (the second push of `latest` is rejected — use
  `IMMUTABLE_WITH_EXCLUSION` if a tool really needs it), and never deploy `latest` anywhere

## Application Pipelines (server / client repos)

`knowledge/templates/app-cicd/` (installed and fitted by `/app-cicd`, Stage 3c) is a **starting point
evaluated on a date, not a fixed bundle**. What is fixed is the requirement below; which tool meets it
is decided per repo, after the evaluation below — including for the kit's own defaults.

### The requirement — every app repo, whatever the tools
- Required checks on every PR: the repo's own build/test · SAST · a dependency scan of the lockfiles ·
  the secret scan (`secret-scan.yml`, Stage 6) · for a container: Dockerfile lint and an image scan
  **before** the push · a lint and security audit of the workflows themselves
- Blocking policy: SAST blocks on what the PR **introduces** (diff/baseline-aware); dependency and
  image scans block on HIGH/CRITICAL **with a fix available**. An accepted risk is an ignore entry with
  a reason and an expiry — never a lowered threshold
- No `paths:` filter on a workflow that provides a required check

### Choosing a tool — evaluate before it goes into a repo
Run the checks for every candidate (kit default included) and record the outcome in the app repo's
`docs/cicd-decisions.md` — tool, version pinned, date checked, why, when to look again:
- **Fit** — covers this repo's languages, lockfiles and platform. Needs nothing the team lacks: a
  server (SonarQube), a licence (Snyk), a public repo or GitHub Code Security (CodeQL on private
  repos, dependency-review-action)
- **Already in place** — an org-standard tool (SonarQube, Snyk, GHAS, the cluster's GitOps controller)
  beats adding a second one for the same job; two tools for one job only with a written reason
- **Maintained and current** — latest release, its date, and advisories against the pinned version
  checked at install time (`.claude/skills/app-cicd/scripts/tool-currency.py`); archived, deprecated,
  or no release in ~12 months → look for the successor. Latest is not automatically best: a major released last week (a rewrite, a new CLI)
  gets its first patch releases before it gates production
- **Trustworthy** — upstream advisories and supply-chain incidents checked: pin to a release
  published *after* any incident, by commit SHA (March 2026: 76 of 77 `trivy-action` tags were
  rewritten to credential-stealing commits — CVE-2026-33634)
- **Licence and data** — licence fits internal use; nothing about the repo leaves by default
  (Semgrep `--metrics=off`; no SaaS upload without approval)
- **Signal** — run it once on the current code (`verify.sh --baseline`). A gate that fails every
  build on day one is switched off within a week; tune it before it blocks

### Deployment follows the platform — never the template
- **ECS** → register the task definition by digest and let the service's controller deploy it
  (CodeDeploy blue/green in the module library; rolling or native blue/green otherwise)
- **Kubernetes** → whatever the cluster already runs. A GitOps controller (Argo CD *or* Flux): CI
  writes the digest to the GitOps repo and holds no cluster credentials. No controller: a CI deploy
  (`helm upgrade --atomic`, OIDC → an EKS access entry scoped to the namespace). Adding a controller
  is an infrastructure decision for the spec (G1) — never a side effect of a pipeline template
- **Static front end** → S3 + CloudFront (Deployment Patterns below)
- **Lambda (zip package)** → update the code by hash, publish a version, invoke it, move the alias.
  Terraform owns the function and ignores its code
- Anything else (a container-image function, App Runner, Beanstalk, on-prem) → the platform's native
  deploy path, chosen with the same criteria

### Invariants — every tool, every target
- Container targets: build, scan, push and deploy run in **one job** behind the GitHub Environment —
  GitHub drops any job output containing a secret (the ECR URI carries the account ID), and Required
  reviewers ask once per job. **Static front ends and zip-packaged functions split** into a `build` job
  with no id-token and no environment, and a `deploy` job that runs only the AWS CLI on the checked
  artifact: `npm ci` runs every dependency's install scripts, and in a job with `id-token: write` any
  of them could mint the production OIDC token
- **Production is gated in the pipeline AND in settings — neither is enough alone.** The CD `setup` job
  deploys to production only a release tag (`vMAJOR.MINOR.PATCH[-suffix]`) whose commit is on the
  release branch and whose newest **push** run of each required workflow there is green. That check runs
  from the tagged commit, so it stops mistakes, not someone who may create `v*` tags and edits it. Two
  settings stop that and are required **before the production role exists**: a tag ruleset on who creates
  `v*`, and a `production` environment that admits only `v*` tags. On a **private** repo,
  environments need Pro/Team (Free has none) and Required reviewers need Enterprise Cloud — never
  promise an approval gate the plan does not have
- Runtime configuration of an ECS service is the pipeline's (the house `ecs` module registers empty
  `environment`/`secrets`): committed `deploy/ecs/<env>.env` (plain) and `deploy/ecs/<env>.secrets`
  (keys of the app secret, never values), authoritative when present
- A re-run reuses the image the registry already holds for that SHA (re-scanned), never rebuilds it
- OIDC trust per environment: `sub = <sub prefix>:environment:<env>`, exact — never `repo:<org>/<repo>:*`.
  The prefix is `repo:<org>/<repo>`, or `repo:<org>@<org-id>/<repo>@<repo-id>` for a repo created,
  renamed or transferred after 2026-07-15; read it, never guess it:
  `gh api repos/<org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix`
- `permissions: {}` at workflow level, each job granted only what it uses; `persist-credentials:
  false` on every checkout; actions pinned by SHA, images by digest, kept current by Dependabot (with
  a cooldown) or Renovate

## Deployment Patterns
- **Backend (ECS):** Build Docker → image scan → Push ECR → Register task def (by digest) → schema
  migration as a one-off task of the new revision (optional; **expand-only** — the old revision keeps
  serving during the shift and any rollback runs old code on the new schema) → CodeDeploy blue-green
  (`aws-actions/amazon-ecs-deploy-task-definition` also handles an ECS-controller service)
- **Frontend (Static):** Build (no cloud credentials) → S3 sync (content-hashed files first — decided
  per file name, never per directory — long immutable cache; then the rest, `no-cache`) → CloudFront
  invalidation with wait → smoke test → prune only what neither this release nor the previous one
  has — in that order, so no page, not even one cached in an open tab, is served whose scripts are
  missing. A site behind a gate is smoke-tested through it (expected status without credentials, then
  with them), not exempted
- **Backend (Lambda, zip):** Build (no cloud credentials) → size, architecture and secret checks on the
  zip → update code, verified by `CodeSha256` → publish a version → invoke that version with a
  read-only event → move the alias. Rollback = move the alias back. Callers on `$LATEST` lose both the
  pre-traffic check and the instant rollback
- Include GitHub Step Summary for deployment logging
- Include rollback information in summary

## Best Practices
- Cache dependencies (pip, npm, Docker layers) for faster builds
- Use `set -e` in shell scripts for fail-fast behavior
- Validate environment variables are non-empty before using them
- Add `timeout-minutes` to long-running steps (e.g., deployment wait)
