# CI/CD decisions — <repo>

Why this repo's pipeline uses the tools it does. Written by `/app-cicd` (Stage 3c) from an evaluation
on the date below; edit it when a decision changes. A tool is not "the standard" because the kit
shipped it — it is here because it passed the checks in `.claude/rules/cicd.md` → *Choosing a tool*
for **this** repo.

- **Evaluated:** <YYYY-MM-DD> · **Kit version:** <guideline repo commit> · **Re-evaluate by:** <date, ≤ 6 months>
  · **Owner:** <person or team who runs `/app-cicd --upgrade` by that date — nothing else will remind anyone>
- **Repo:** <server | static client | function> · languages <…> · lockfiles <every one, with its directory> · deploys to <ECS | Kubernetes (<controller>) | S3 + CloudFront | Lambda | …>
- **Runtime version comes from:** <.nvmrc | .node-version | exact engines | Dockerfile | TODO — see Open items>
- **Already in the org:** <SonarQube server? GHAS / Code Security? Snyk? GitOps controller? Renovate?>

## Capabilities → tool

| Capability (required) | Tool chosen | Pinned | Why this one, here | Considered, not chosen — why | Re-evaluate when |
|---|---|---|---|---|---|
| Build / test | the repo's own scripts | — | | | |
| SAST | | | | | |
| Dependency scan (SCA) | | | | | |
| Secret scan | Betterleaks (`secret-scan.yml`, Stage 6) | | | | |
| Dockerfile lint | | | | | |
| Image scan (before push) | | | | | |
| Workflow lint / audit | | | | | |
| Dependency updates | | | | | |
| Deploy | | | | | |
| Migrations (ecs) | `MIGRATE_COMMAND` one-off task, expand-only — or none | | | | |
| Notification | `DEPLOY_NOTIFY_TOPIC` (chatbot_slack) — or GitHub's own e-mails only | | | | |

Evidence for "Pinned": `tool-currency.py` output on the evaluation date (latest release, date,
advisories affecting the pinned version) — paste the table below.

```
<tool-currency.py output — or "same kit and target as <repo>, evaluated the same day">
```

Incident search on <date>: `<the one combined query>` → <nothing new | what, and what was done>.

## Project gates

Checks this repo has that no capability above covers — a privacy grep over the build output, a contract
check against the API, a bundle-size budget. They run in the `build / test` job, so its required check
covers them; listed here so an upgrade does not drop them.

| Gate | Command | What it protects |
|---|---|---|
| | | |

## First-run baseline

`verify.sh --baseline` on <date>: secrets <n> · Semgrep <n> blocking · Grype <n> · Trivy <n | n/a>.

With `--local` this is the gate itself: `verify.sh --local`, and on a new clone first
`git config core.hooksPath .githooks`.
What was done about each: <fixed / accepted in .grype.yaml|.trivyignore|.gitleaksignore until <date>
because … / left for the team>.

## Steps added to the templates

What the platform needs beyond the kit — the `app-cicd:pre-upload` / `post-upload` blocks, a changed
job — with every AWS action it adds to the deploy role. "None" is a good answer.

## Accepted risks and deviations

| What | Why | Accepted by | Until |
|---|---|---|---|
| | | | |
