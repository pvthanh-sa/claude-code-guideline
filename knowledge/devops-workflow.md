# DevOps Workflow — Spec → Init → IaC → Configure → Deliver → Review

A **human-in-the-loop** pipeline for the Solution Architect / SRE / Security Engineer roles,
built on Claude Code Core. It chains the existing skills, agents, and rules into one
end-to-end flow **with an approval gate at every stage transition** — Claude never auto-advances.

> **Philosophy:** Claude is the co-pilot, **the human is the driver**. Each step is a discrete
> skill: when it finishes it **STOPS**, presents its output, and waits for your approval. There is
> no "run everything automatically" mode.

> 📖 **Want a hands-on, step-by-step guide (worked example, checklists, troubleshooting)?**
> See [`pipeline-usage-guide.md`](pipeline-usage-guide.md). The file below is just the quick map.

---

## Pipeline map

```
  [Infrastructure request / change]
       │
   ┌───▼────────────────┐   ── G1 ──►  you approve the SPEC
   │ 1. SPEC            │
   │   /spec-architect  │   interactive spec-building (well-architected + pricing)
   └───┬────────────────┘
       │  docs/specs/<name>.spec.md (approved)
   ┌───▼────────────────┐   ── G2 ──►  you approve CLAUDE.md + scaffold
   │ 2. INIT           │
   │   /init-project    │   detect stack (reads spec) → CLAUDE.md + .mcp.json + skills
   └───┬────────────────┘
       │
   ┌───▼────────────────┐   ── G3 ──►  you approve `terraform plan` BEFORE apply
   │ 3. IAC            │   TERRAFORM-ONLY — skip entirely if the project has no .tf
   │   /iac-implement   │   reuse/author modules → scaffold env → CI gate → fmt/validate/tflint/checkov/trivy/plan
   └───┬────────────────┘
       │  (you run `terraform apply tfplan`)
       │
   ┌───▼────────────────┐   ── G3b ─►  you approve the role + its --check --diff, then YOU run it
   │ 3b. CONFIGURE      │   optional — only when the stack has hosts to configure
   │   /ansible-implement│  runbook/bash → idempotent role → yamllint/syntax/ansible-lint → --check --diff
   └───┬────────────────┘
       │
       │    ┌────────────────────┐   ── G3c ─►  you approve the workflows + verify; YOU wire GitHub and merge
       ├───►│ 3c. DELIVER        │   in EACH server/client repo, once the infra it deploys to exists
       │    │   /app-cicd        │   evaluate tools for THIS repo → App CI (build/test · SAST · SCA · image scan · workflow audit)
       │    └────────────────────┘   + CD by platform: ECS | GitOps (the cluster's Argo CD/Flux) | S3+CloudFront
       │
   ┌───▼────────────────┐   ── G4 ──►  you approve the report → go / fix / no-go
   │ 4. REVIEW         │
   │   /infra-review    │   PARALLEL Workflow, stack-aware: security + infra + cost (TF)
   │                    │   and/or security + ansible (idempotency, secrets, targeting) → one report
   └───┬────────────────┘
       │
   ┌───▼────────────────┐   ── G5 ──►  you approve the document + diagram
   │ 5. DOCUMENT       │
   │   /infra-document  │   living doc + validated infra.drawio + auto-exported infra.png + README
   └───┬────────────────┘
       │
   ┌───▼────────────────┐   ── G6 ──►  secret scan clean → you `git push`
   │ 6. SECRET SCAN    │
   │   /secret-scan     │   Betterleaks/Gitleaks tool gate (pre-push hook + CI)
   └────────────────────┘
```

> **Sessions:** Stage 1 runs in a throwaway session (`claude --mcp-config …`); Stage 2 needs its own
> session in the new project dir, then a **restart** to load `.claude/`. **Stages 3 → 3b → 4 → 5 → 6
> all run in that one project session** — no restart between them (and the in-session context carries
> the review results into the doc). Use `/compact`, not a new session, if it gets long. Stage 3c is
> the exception: it runs in each **application** repo, so each app repo gets its own session.

---

## Human Gates

| Gate   | After step        | You receive                                                                | You decide                                                                 | After approval, run                                       |
| ------ | ----------------- | -------------------------------------------------------------------------- | -------------------------------------------------------------------------- | --------------------------------------------------------- |
| **G1** | `/spec-architect` | `docs/specs/<name>.spec.md` + list of open decisions                       | Is the spec right? Services/cost/SLO OK?                                   | create project folder → `/init-project`                   |
| **G2** | `/init-project`   | `CLAUDE.md` (tracked) + `.claude/` & `.mcp.json` (**gitignored** — public-repo safe)      | Stack detected correctly? CLAUDE.md correct? Fill `.mcp.json` placeholders | **branch on the detected stack:** Terraform → `/add-dir` custom-infra → `/iac-implement <spec>`; **Ansible-only → `/ansible-implement <spec> ansible/`** (skip G3) |
| **G3** *(Terraform-only; an Ansible-only project goes straight from G2 to G3b)* | `/iac-implement`  | `terraform plan` output (NO apply)                                         | Plan correct? Resources sensible? Right modules reused?                    | you run `terraform apply tfplan` OR `/infra-review <env>`; after apply: scripted functional verify + (labs) same-day teardown |
| **G3b** | `/ansible-implement` *(optional)* | role/playbook code + the step→module map + a reviewed `--check --diff` | Does the mapping hold? Is the diff what you expect? Which steps stayed manual? | **you** run `ansible-playbook … --limit <host> --diff` twice (second must be `changed=0`), paste both back |
| **G3c** | `/app-cicd` *(each app repo)* | `docs/cicd-decisions.md` (each tool evaluated for this repo) + `app-ci.yml` + one `app-cd-*.yml` + configs, `verify.sh` PASS, a first-run baseline, and the Terraform/GitHub wiring as commands | Tools right for this repo? Target matches the platform? First CI run green or understood? | **you** create the GitHub Environments/vars/secrets, commit on a branch, open the PR, set required checks; merging deploys |
| **G4** | `/infra-review`   | one merged report (severity + savings + go/no-go), saved to `docs/reviews/<env>-<date>.md`; stack-aware roster; add `--live` (Terraform/AWS only) after deploy for a read-only drift + live-posture check | Which items to fix? Go or no-go?                                           | ask Claude to fix specific items, then `/infra-document`  |
| **G5** | `/infra-document` | `docs/infrastructure.md` + `docs/diagrams/infra.drawio` (validator-gated) + auto-exported `infra.png` + `README.md` | Doc accurate? Diagram correct? README clear?                              | review doc + PNG, commit (fallback: export PNG + delete Mermaid) |
| **G6** | `/secret-scan`    | scan result + installed guardrail (Betterleaks/Gitleaks)                   | Clean? any real leak to rotate?                                            | `git push` (pre-push hook + CI re-scan as backstop)       |

> **Safety invariant:** `settings.json` (copied into the project by `/init-project` if absent)
> denies `terraform destroy`, `terraform apply -auto-approve`, and ad-hoc `ansible <pattern> -m …`;
> `ansible-playbook` is deliberately not allow-listed at all (prefix matching cannot express "only
> with `--check`"). No skill in the pipeline auto-`apply`s, runs a playbook against a host, or
> auto-commits — it always stops at a gate for you to decide. Treat the permission list as a
> speed-bump, not a boundary: it cannot see through `bash -c`, `env`, or `xargs`.

---

## Who does what at each stage

| Stage       | Primary skill                         | Agent / Workflow                                                                       | MCP used                                                          | Rules applied                                         |
| ----------- | ------------------------------------- | -------------------------------------------------------------------------------------- | ----------------------------------------------------------------- | ----------------------------------------------------- |
| 1. Spec     | `spec-architect`, `cloud-architect`   | —                                                                                      | `well-architected`, `aws-pricing`, `aws-knowledge`                | `security.md`                                         |
| 2. Init     | `init-project`                        | (copies `infra-reviewer`, `cost-optimizer`, `security-auditor`)                        | `aws-api`, `terraform`, `well-architected`, …                     | all copied rules                                      |
| 3. IaC      | `iac-implement`, `terraform-engineer` | `infra-reviewer` (quick check while writing)                                           | `terraform`, `iac`, `aws-api`                                     | `terraform.md`, `security.md`, `docker.md`, `cicd.md` |
| 3b. Configure | `ansible-implement`, `ansible-engineer` | —                                                                                    | **none** (the catalog's `ansible` server is Red Hat AAP — not this stack) | `ansible.md`, `security.md`, `cicd.md`      |
| 3c. Deliver | `app-cicd`, `devops-engineer`         | —                                                                                      | **none** (reads Terraform output *names*; never calls AWS/GitHub) | `cicd.md`, `docker.md`, `security.md`                 |
| 4. Review   | `infra-review` (writes `docs/reviews/`) | **Workflow `infra-review`**, roster by stack → `security-auditor` + `infra-reviewer` + `cost-optimizer` (TF) and/or `ansible-reviewer` | `aws-api`, `cloudwatch`, `iam`, `aws-pricing`, `well-architected` | `security.md`, `terraform.md`, `ansible.md`  |
| 5. Document | `infra-document`                      | —                                                                                      | (optional `aws-api` for live outputs)                             | —                                                     |
| 6. Secret scan | `secret-scan`                      | external tool: **Betterleaks** (fallback Gitleaks)                                     | —                                                                 | `security.md`, `cicd.md` |

---

## Step-by-step

### Step 1 — Build the spec: `/spec-architect <name>`

Claude interviews you (workload, traffic, environments, compliance, budget, RTO/RPO), consults
Well-Architected + pricing, then writes `docs/specs/<name>.spec.md` per
[`templates/infra-spec-template.md`](templates/infra-spec-template.md).
**→ Stop at G1.** Read the spec carefully, edit the file directly if needed, then move to step 2.

### Step 2 — Bootstrap the project: `/init-project`

```bash
mkdir -p ~/Documents/Devops/<project-name> && cd ~/Documents/Devops/<project-name>
cp /path/to/docs/specs/<name>.spec.md docs/specs/   # bring the spec over so init can read it
claude
```

In the session: `/init-project`. The skill reads the spec (if present) for more accurate stack
detection, generates `CLAUDE.md` + `.mcp.json`, and copies the relevant skills/agents/rules.
**→ Stop at G2.** Fill the placeholders in `.mcp.json` (see
[`aws-iam-mcp-setup.md`](aws-iam-mcp-setup.md)), review `CLAUDE.md`, restart.

### Step 3 — Implement IaC: `/iac-implement docs/specs/<name>.spec.md [env-dir]`

> **Skip this whole step when the project has no Terraform.** G3 is not optional-by-preference, it is
> Terraform-specific: Phase 0 hard-exits without `TF_MODULE_LIB`, and the whole stage is built around
> the `MODULES.md` module library. A configuration-management-only project (hosts you did not
> provision here — on-prem, another provider, hand-made VMs) goes **G2 → G3b** and never touches G3.

First, load the module library:

```
/add-dir $TF_MODULE_LIB                  # the custom-infrastructure clone set in pipeline-usage-guide §1.3
# (optional) reference env to mirror composition style:
/add-dir <path-to-a-reference-env>       # e.g. an env under $TF_MODULE_LIB/environments/
```

The skill reads/generates `MODULES.md` (catalog of 36 modules), maps spec → **reusable** modules
(or authors new project-local ones), scaffolds the env per the tokyo-dev convention, installs the
**CI security gate** (`.github/workflows/iac-scan.yml`), then runs the validate chain
`fmt → validate → tflint → checkov → trivy config → plan` (+ AWS Access Analyzer on IAM policies).
Two misconfig scanners (Checkov + Trivy) catch different issues; the same checks re-run in CI on
every PR (defense-in-depth).
**→ Stop at G3** with the `plan` output. You run `terraform apply tfplan` once approved.

**Why the infra repo has no CD, and the rule that takes its place.** Application repos deploy on
merge (Stage 3c); the infra repo deliberately does not. A Terraform apply is the step that can delete
data, and what a human approves at G3 is the plan. An apply pipeline would also need a CI-held role
able to change everything in the account — the most valuable credential there is. What CD would
guarantee — what is live is what was reviewed and scanned — comes from one rule instead:

- **Production, and any environment someone else depends on: apply only from merged `main`.** Clean
  tree, `HEAD` equal to `origin/main`, a fresh `plan -out=tfplan` from that commit, then
  `apply tfplan`. The iac-scan gate and a reviewer have then seen exactly what goes live. The G3
  report prints the one-line check.
- **A lab or personal dev environment may be applied before the push.** The local G3 gate blocks
  (tools installed or FAIL, tflint errors and Trivy HIGH/CRITICAL stop it), and the change goes
  through a PR before that environment is applied again.
- **Not added yet, and when to add it:** a CI `plan` on every PR with a read-only role, and a nightly
  `plan -detailed-exitcode` for drift. Both need read access to state, which holds secrets, so the
  role needs the state's KMS key and the plan output must stay out of PR logs. They pay off once more
  than one or two people apply to production, or production changes weekly. Until then, run
  `terraform plan` before every change: exit code 2 on a tree you did not change is drift.

**After apply — verify, then plan the teardown** (guide Step 3 §5): script the functional
validation (poll with timeouts — CloudTrail→EventBridge and stream-mapping activation are
eventually consistent; include negative tests + self-cleanup), run Access Analyzer on the
**live** IAM policies for greenfield stacks (plan-time rendering can't see them), and for labs
tear down the same day with `plan -destroy` → `apply tfplan-destroy` — idle-floor services
(aoss/NAT/ALB) bill hourly even when unused; destroying and re-applying later is one command.

### Step 3b — Configure the hosts: `/ansible-implement <source> [ansible-dir]`

**Skip this step entirely** for a serverless or managed-service stack. It exists for the case
Terraform cannot reach: what runs *inside* an EC2 instance or an on-prem box. `<source>` is a spec,
an ops runbook (`docs/runbooks/*.md` — the richest source), or an existing bash script.

The skill **installs any missing gate tool first** (`bootstrap-ansible.sh --ensure`) — a gate is
never skipped for a toolchain reason — then maps every source step to a **native module** (a step
with no module is the only candidate for `command`, and then it carries
`creates:`/`removes:`/`changed_when:`), scaffolds the role with `.example` twins for inventory and
vars, installs `.ansible-lint` / `.yamllint` / the `ansible-scan.yml` CI gate, and runs
`yamllint → --syntax-check → ansible-lint --profile production → --check --diff --limit <one-host>`.

Values that come from infrastructure are **run-time inputs**, never re-declared:
`-e "vpn_psk=$(terraform -chdir=<env> output -raw tunnel1_psk)"`. Terraform provisions; Ansible
configures. A request for cloud resources goes back to `/iac-implement`.

**→ Stop at G3b** with the diff. **You** run the playbook — twice, because idempotency is only
proven by a second *real* run reporting `changed=0`. `--check` cannot prove it: check mode skips
`command`/`shell`, which is exactly the task class that breaks idempotency.

### Step 3c — Deliver the applications: `/app-cicd [--target ecs|gitops|static|lambda] [--infra <env-dir>] [--ci-only] [--local]`

Stages 3, 3b and 6 gate **infrastructure** (`iac-scan.yml`, `ansible-scan.yml`, `secret-scan.yml`).
This step gives each **application** repo — server and client — its own CI/CD, and runs inside that
repo (its own session), after the infra it deploys to is applied.

**Nothing calls it for you.** After `terraform apply`, open each app repo in its own session and type
it — the G3 report of `/iac-implement` prints the exact lines for every app repo in spec §8.2:

```bash
cd ~/Documents/Devops/<api-repo> && claude      # then: /app-cicd --infra <infra-repo>/environments/<env>
cd ~/Documents/Devops/<web-repo> && claude      # then: /app-cicd --infra <infra-repo>/environments/<env>
```

It needs only the applied infra — not G4–G6 of the infra repo; from here the two sides proceed
independently. Before the infra exists, `--ci-only` installs App CI alone; `--local` is for a repo with
no GitHub remote. The walk-through (who runs
what, the GitHub hand-off, when to run it again): [`pipeline-usage-guide.md` → Step 3c](pipeline-usage-guide.md#step-3c--app-cicd-gate-g3c--each-application-repo).

The skill detects the repo (container server, Lambda function or static client) and the platform it
deploys to.
**Before installing anything it evaluates the tools for this repo** — fit with its languages and
lockfiles, what the org already runs for the same job, latest release and advisories against each
pinned version (`tool-currency.py`), licence/data handling, first-run signal — and records the result
in the app repo's `docs/cicd-decisions.md`. The kit's defaults — one tool per job, listed with the
date they were evaluated in [`templates/app-cicd/README.md` → *Tool choices*](templates/app-cicd/README.md#tool-choices--the-evaluated-defaults-and-when-to-switch),
the only place that list is kept — are a starting point, not a bundle. The
deploy path follows the platform: ECS (CodeDeploy blue/green in the module library), a GitOps repo for
a cluster that **already** runs Argo CD or Flux, S3 + CloudFront for an SPA, a version and an alias
for a zip-packaged Lambda function — anything else is proposed and decided at the gate, never forced
into a template. Whatever the tools, the invariants hold: required checks on every PR, scan before
push, deploy by digest, build and deploy behind the GitHub Environment (one job for a container; a
credential-free build job for a static site or a zip),
OIDC per environment, production only from a merged, green release tag — checked in the pipeline, and
locked by two settings that come before the production role: who may create `v*` tags, and a
`production` environment that admits nothing else — and SHA/digest pins kept current by Dependabot.

The deploy roles themselves belong to the infra repo. When the spec lists the app repos (§8.2),
`/iac-implement` creates them at G3 — the module accepts only exact claims and attaches no
permissions of its own, so they are narrow from the first apply; otherwise `/app-cicd` prints them as
the missing contract.

It verifies with the tools CI runs (`verify.sh`: actionlint, zizmor, hadolint; `--baseline` predicts
the first CI run), and prints — never runs — the Terraform contract (OIDC role per environment
narrowed to the repo's exact `sub` for that environment, least-privilege policy, IMMUTABLE ECR) and the
`gh` commands for environments, variables, secrets, tag ruleset and required checks.
**→ Stop at G3c.** You wire GitHub, commit, open the PR, and merge — the merge is the first deploy.
G3c is the review of the app pipeline (`/infra-review` covers Terraform and Ansible only); after it,
`CODEOWNERS` puts a second person on every workflow, `deploy/` and ignore-file change, and
`/claude-review-setup` is recommended in every app repo.

### Step 4 — Review before/after deploy: `/infra-review <env-dir>`

Calls the `infra-review` Workflow, which runs several perspectives **in parallel** and merges them
into **one** report with severity + estimated savings + a go/no-go recommendation. The roster
follows what the target actually contains: Terraform → security / infra-best-practice + waste /
cost; Ansible → security / idempotency + secrets + privilege + targeting safety; a repo with both →
all four, one report. **This is the review gate for both stacks** — there is no separate Ansible
review. The report is **saved to `docs/reviews/<env>-<date>.md`** so Stage 5 (and later sessions)
can read it. A single AI pass isn't exhaustive — add **`--deep`** to loop the finders until 2
consecutive rounds find nothing new (the deterministic baseline is the checkov/tflint, ansible-lint
and gitleaks tool gates).
**→ Stop at G4.** You choose which items to fix; Claude lists the work and waits for your
confirmation before changing any code.

### Step 5 — Document the infrastructure: `/infra-document <env-dir>`

Derives the as-built architecture from the Terraform module wiring + spec and writes a **living
document** `docs/infrastructure.md`, an editable AWS-grouped `docs/diagrams/infra.drawio` **gated
by a stencil/geometry validator**, and an **auto-exported `docs/diagrams/infra.png`** that Claude
visually verifies (a temporary Mermaid mirror is emitted only when PNG export is impossible on the
machine). When an `ansible/` tree exists it adds a **§4.1 Configuration management** table — role,
what it configures, host group, and the `terraform output` values piped in at run time — because a
doc that stops at the instance leaves half the system undescribed. Re-run it whenever the infra
changes.
**→ Stop at G5.** Review the PNG + doc, then commit (fallback machines: export the PNG manually
and delete the Mermaid block). Claude does not commit.

### Step 6 — Secret scan before push: `/secret-scan [--setup | --scan]`
The last gate before code reaches GitHub. Scanning is done by a **tool** — **Betterleaks**
(fallback **Gitleaks**), both reading `.gitleaks.toml`. `--setup` installs the guardrail (config +
a pre-push hook + a `secret-scan.yml` CI workflow); `--scan` (default) runs a scan now.
Enforced at two layers: the local pre-push hook blocks `git push` on a leak, and the CI workflow
scans the full history of each pushed commit or PR (plus every branch weekly). You can also install it by hand from
[`templates/secret-scan/`](templates/secret-scan/README.md).
After setup you don't have to call the skill each time — the pre-push hook scans automatically on
`git push`, CI scans on push/PR, and you can run the tool manually (`betterleaks git . --redact
--config .gitleaks.toml`, or via Docker). Use `/secret-scan` when you want the AI to scan **and**
triage/fix findings. See the [pipeline guide](pipeline-usage-guide.md#step-6--secret-scan-gate-g6)
for all four run methods.
**→ Stop at G6.** If clean, you `git push`. If a real secret is found, remove it **and rotate it**.

---

## When to use Plan Mode before the pipeline

Per `.claude/CLAUDE.md`: production changes, new module/service/environment design, migration
strategy, cost-optimization reviews, security-architecture decisions → enable Plan Mode during the
Spec/IaC steps.

## Related

- [`pipeline-usage-guide.md`](pipeline-usage-guide.md) — **detailed A→Z guide (with a worked example)**
- [`setup-new-project.md`](setup-new-project.md) — install & symlink the pipeline skills
- [`templates/infra-spec-template.md`](templates/infra-spec-template.md) — spec template (Stage 1)
- [`templates/infra-document-template.md`](templates/infra-document-template.md) — infra doc template (Stage 5)
- [`templates/app-cicd/`](templates/app-cicd/README.md) — App CI + CD workflows, tool choices, Terraform → GitHub contract (Stage 3c)
- [`templates/secret-scan/`](templates/secret-scan/README.md) — secret-scan config + hook + CI workflow (Stage 6)
- [`mcp-devops-setup.md`](mcp-devops-setup.md) · [`aws-iam-mcp-setup.md`](aws-iam-mcp-setup.md)
