# CI/CD decisions — <repo>

Why this repo's pipeline uses the tools it does. Written by `/app-cicd` (Stage 3c) from an evaluation
on the date below; edit it when a decision changes. A tool is not "the standard" because the kit
shipped it — it is here because it passed the checks in `.claude/rules/cicd.md` → *Choosing a tool*
for **this** repo.

- **Evaluated:** <YYYY-MM-DD> · **Kit version:** <guideline repo commit> · **Re-evaluate by:** <date, ≤ 6 months>
  · **Owner:** <person or team who runs `/app-cicd --upgrade` by that date — nothing else will remind anyone>
- **Repo:** <server | static client> · languages <…> · lockfiles <…> · deploys to <ECS | Kubernetes (<controller>) | S3 + CloudFront | …>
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
<tool-currency.py output>
```

## First-run baseline

`verify.sh --baseline` on <date>: Semgrep <n> blocking · Grype <n> · Trivy <n>. What was done about
each: <fixed / accepted in .grype.yaml|.trivyignore until <date> because … / left for the team>.

## Accepted risks and deviations

| What | Why | Accepted by | Until |
|---|---|---|---|
| | | | |
