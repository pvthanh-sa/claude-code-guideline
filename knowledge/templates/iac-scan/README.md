# IaC scan CI gate (Stage 3 — defense-in-depth Layer 3)

The deterministic IaC checks run **locally** when you run `/iac-implement` (gate G3). This workflow
runs the **same checks server-side on every PR/push**, so nothing merges unscanned even if the local
flow is skipped — the standard production "local gate + CI gate" pattern (mirrors `secret-scan.yml`).

## What it runs

| Step | Tool | Blocking? |
|------|------|-----------|
| Format | `terraform fmt -check` | ✅ blocks |
| Syntax/validity | `terraform validate` (per dir, `-backend=false`) | ✅ blocks |
| Lint | `tflint --minimum-failure-severity=error` | ✅ errors block (warnings print, don't block) |
| Misconfig #1 | **Checkov** (1000+ policy-as-code rules) | report-only → run summary (+ Security tab on public repos) |
| Misconfig #2 | **Trivy config** (tfsec successor) — whole tree, then each Terraform root again with its own tfvars | ✅ **blocks on HIGH/CRITICAL** |

Two misconfig scanners on purpose: Checkov and Trivy have different rulesets and catch different
issues. Checkov runs in **report mode** (Checkov CE has no severity threshold, so hard-failing on
every rule is too noisy); Trivy is the **hard gate** because it supports `--severity`.

### Why Trivy runs twice

Trivy reads no `terraform.tfvars` on its own, so a whole-tree scan evaluates every module with its
variables' **defaults**. A module that is safe by default and opened up by one environment —
`ssh_cidrs = ["0.0.0.0/0"]` in `environments/prod/terraform.tfvars` — passes it silently. The second
pass scans each root (a directory with a `provider` or `backend` block) that has a
`terraform.tfvars` or `*.auto.tfvars`, with **only that root's** files; a single repo-wide
`--tf-vars` would give every root the values of every environment. Verified: the whole-tree pass
exits 0 on that fixture, the per-root pass reports AWS-0107 (HIGH) for `prod` only.

It only sees what is committed. Values kept in a gitignored tfvars, or passed with `-var` at plan
time, are not scanned here — the local G3 gate (`/iac-implement`) runs the same two passes on the
working tree, and `terraform plan` remains the final word.

The Trivy **binary** is pinned (`version: v0.76.2` on `setup-trivy`; older than v0.71.1 is
GHSA-mcj4-mphf-j9ff, HIGH) and its Actions cache is off — the same rule as the app kit
(`rules/cicd.md`).

### Where findings show up — depends on repo visibility

Code scanning (the Security tab) requires **GitHub Code Security / Advanced Security on private and
internal repos**. The workflow therefore gates the two SARIF uploads on
`!github.event.repository.private || vars.CODE_SCANNING == 'true'`:

| Repo | SARIF upload | Where you read findings |
|------|--------------|--------------------------|
| Public | runs | Security tab **+** run summary |
| Private/internal **with** Code Security, repo variable `CODE_SCANNING=true` | runs | Security tab **+** run summary |
| Private/internal, no Code Security | **skipped** (clean grey, no error) | **Run summary** (Checkov counts + full report in a `<details>`), job log (Trivy's table), and Trivy failing the job |

The skip is deliberate rather than `continue-on-error`: a step that fails or warns on *every* run
trains people to ignore the colour, and would also mask a genuine upload failure. The workflow cannot
detect Code Security by itself, so after enabling it set the variable once:
`gh variable set CODE_SCANNING --body true`.

Because Checkov is report-only, it needs a destination people actually see. Step **4b** writes its
pass/fail counts and check list to `$GITHUB_STEP_SUMMARY`, which renders on the workflow-run page —
so a rising failed-check count is noticeable even with no Security tab.

## Install

Automatic (preferred): `/iac-implement` installs/refreshes it into `.github/workflows/iac-scan.yml`.
Manual: copy `iac-scan.yml` to `.github/workflows/`. CI needs no local tools (the workflow installs
them itself).

### Local tools (for the fast G3 gate — optional but recommended)

CI is the enforced gate; installing the tools locally gives you the same checks before you push:

```bash
# binaries
brew install tflint checkov trivy            # macOS / Linuxbrew
# or: pipx install checkov; tflint/trivy from their GitHub releases

# no-install fallback via Docker (note the GHCR ref — the Docker Hub aquasecurity/trivy is retired):
docker run --rm -v "$PWD":/repo ghcr.io/aquasecurity/trivy:0.76.2 config /repo --severity HIGH,CRITICAL
#   …then per root with its tfvars, as CI does: add  --tf-vars /repo/environments/prod/terraform.tfvars /repo/environments/prod
docker run --rm -v "$PWD":/repo bridgecrew/checkov:latest -d /repo --framework terraform --compact
```

## Tuning

- **Make Checkov blocking:** remove `--soft-fail` and curate a `.checkov.yaml` (`skip-check: [CKV_AWS_123]`)
  to silence accepted findings.
- **Adjust Trivy severity:** edit `--severity HIGH,CRITICAL` in both passes (e.g. add `MEDIUM`).
- **Accept one finding, never by lowering the threshold:** an entry in the Terraform root's own
  `<root>/.trivyignore.yaml` with `id`, `statement` (why) and `expired_at` (until when, at most a year
  out) — it applies to that environment only, including a Dockerfile or manifest inside that root.
  Findings outside the roots (top-level Dockerfiles, Kubernetes, shared modules on their defaults) go
  in `.trivyignore.yaml` at the repo root, with `paths:`. The gate parses each file and fails an entry
  without a `statement`, without a valid `expired_at` or with one more than a year out, any key other
  than `id`/`statement`/`expired_at`/`paths`, and a plain `.trivyignore`: Trivy would apply that one
  to every environment, so one lab exception would silence production. Trivy itself stops honouring
  an entry after its `expired_at`; the yearly cap makes sure someone decides again.
- **Severity policy (production norm):** Critical → block; High → block or manual-approve; Medium/Low → log.
- **Branch protection:** mark the check **Required** — it is listed as
  `fmt / validate / lint / misconfig` (the job's `name:`) — so PRs can't merge red. The template
  ships **without** `paths:` filters precisely so this is safe — see "Why no paths filter" below.
- **A check must have run once before it can be marked Required** — GitHub's picker only lists checks
  it has seen. Open one PR that exercises the workflow, then set branch protection.

## Why no `paths:` filter

A required status check must be able to report on **every** PR. A workflow skipped by a path filter
reports *no* status, and GitHub cannot distinguish "skipped" from "not started" — so a required check
that can be skipped blocks any PR outside those paths **forever**: nothing failed, nothing to re-run,
nothing to fix. (The filter is evaluated over the PR's whole base…head diff, so a PR that adds a file
and removes it again locks itself out too.)

The cost is ~2-4 min of runner time on PRs that change no Terraform. Take it — one deadlocked PR
costs more than a year of that. It also closes a real gap: the scanners read the **whole tree**, not
the diff, so a finding arriving via a merge into a stale branch is only caught by a run that was not
filtered away.

**If minutes are genuinely scarce (large monorepo):** do not filter the *trigger*. Keep it unfiltered
so the job always reports, and gate the expensive **steps** on a change-detection step (e.g.
`dorny/paths-filter`, SHA-pinned per `rules/cicd.md`). The check still reports success on every PR —
it just does no work when nothing relevant changed.

**Repos that may contain zero `.tf` files:** confirm fmt/tflint/checkov/trivy all exit 0 on an empty
tree before relying on this; only `terraform validate` guards that case here.

## Gotchas

- **If you ever add a `paths:` filter back** (instead of gating steps, above): the first push to an
  empty repo then never triggers the workflow — the initial commit has no parent to diff against, so
  nothing matches — and `paths` on `pull_request` uses a three-dot diff (merge-base…head) while `push`
  uses two-dot. Testing one does not prove the other; the PR path is the one that guards merges.
- **A root with no tfvars of its own** is covered only by the whole-tree pass (variable defaults).
  If a root takes its values from elsewhere (a wrapper script, `-var-file` from another directory),
  add that file to the root as `*.auto.tfvars` or extend the pass-2 loop.

## Complements (not replaced by) this gate

- **Secrets:** `secret-scan.yml` (Stage 6) — separate gate.
- **AI review:** `/infra-review` (G4) — contextual security/cost judgment tools miss.
- **Runtime (Layer 5, outside this pipeline):** AWS Config conformance packs, Security Hub, GuardDuty,
  Inspector, drift detection — continuous monitoring after deploy.
