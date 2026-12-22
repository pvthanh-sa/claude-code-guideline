# Claude Core Setup — Personal DevOps/SRE Toolkit

A highly customized, reusable toolkit designed for DevOps Engineers, SREs, and Cloud Architects. This repository encapsulates comprehensive infrastructure knowledge, secure CI/CD patterns, and cloud best practices (AWS/Terraform for provisioning, Ansible for configuration), allowing Claude Code to act as an advanced infrastructure co-pilot.

---

## 🏗 Structure & Capabilities

The core configuration is located in the `.claude/` directory and can be copied to any project to instantly arm it with top-tier DevOps capabilities.

### 1. Project Context (`.claude/CLAUDE.md`)
The `CLAUDE.md` sets the standard persona: a Senior DevOps/SRE Engineer prioritizing reliability, security, automation, and cost-efficiency. It defines default tools (Terraform, Ansible, GitHub Actions, Docker, ECS Fargate, Postgres) and global conventions.

### 2. Agents (`.claude/agents/`)
Specialized subagents configured for specific large-scale audits and investigations:
- **`infra-reviewer`**: Reviews Terraform/Kubernetes/Docker code for naming, tagging, security, and cost optimizations.
- **`security-auditor`**: Scans for secrets exposure, IAM misconfigurations, missing encryption, and network isolation gaps.
- **`incident-responder`**: Operates during outages to triage, diagnose, and suggest remediation for AWS infra.
- **`cost-optimizer`**: Analyzes state/resources for right-sizing, reserved instances, storage lifecycle tweaks.
- **`ansible-reviewer`**: Reviews playbooks/roles for idempotency, secret handling, privilege scope, targeting safety.

### 3. Rules (`.claude/rules/`)
Enforced coding standards across different file types:
- **`terraform.md`**: Enforces naming targets, tag merging, S3 backend locks, and prohibits auto-approve.
- **`ansible.md`**: The Terraform/Ansible boundary, FQCN + idempotency, Vault vs Secrets Manager, targeting safety.
- **`docker.md`**: Multi-stage builds, non-root users, pinning base images, layer minimization.
- **`kubernetes.md`**: Resource requests/limits, network policies, non-root constraints.
- **`cicd.md`**: GitHub Actions OIDC auth (no long-lived keys), environments, concurrency settings.
- **`security.md`**: Globals preventing hardcoded credentials, wildcard IAM permissions in prod.

### 4. Skills (`.claude/skills/`)
Domain skills, on top of the eight pipeline stages below. Simply type `/` in Claude Code to see and trigger them:
1. `terraform-engineer`: **(Custom)** Handles module development, state management, and infra review.
2. `devops-engineer`: **(Custom)** Encodes strict CI/CD patterns, deployment strategies, release automation.
3. `ansible-engineer`: **(Custom)** Playbook/role authoring, inventory design, Vault, the verify ladder.
4. `kubernetes-specialist`: EKS context, Ingress controllers, Helm operations.
5. `cloud-architect`: AWS Well-Architected Framework guidance.
6. `postgres-pro`: Aurora optimization, performance, JSONB tuning.
7. `security-reviewer`: Vetting Code/IaC using Checkov/Trivy patterns.
8. `database-optimizer`: General DB Indexing, query tuning.
9. `monitoring-expert`: Prometheus, Grafana, OpenTelemetry, alert rules.
10. `sre-engineer`: SLOs, SLIs, toil reduction, error budgets.
11. `chaos-engineer`: Infrastructure chaos design, game days.
12. `cli-developer`: Internal tooling (Go/Node/Python CLIs).
13. `secure-code-guardian`: OWASP prevention.
14. `lb-keepalive`: **(Custom)** Aligns keep-alive / idle timeouts across CDN → LB → proxy → app → outbound clients (the intermittent-502 race), any runtime, with a language-agnostic check script.
15. `claude-review-setup`: **(Custom)** Installs/upgrades the Claude PR review GitHub workflow in any repo (app or IaC): a read-only reviewer with stack profiles, verifier subagents and a `repo-context.md` written from the codebase. Kit: `knowledge/templates/claude-review/`.
16. `dual-engine-study`: **(Custom)** Builds a study guide for a complex IT subject (Kubernetes, AWS, ...) with two engines: NotebookLM as a closed-world tutor grounded in your docs (trace, predict, diagnose) and Gemini as an open-world mentor (analogies, production incidents, design, interviews). Ships the method (`framework.md`), templates, a NotebookLM sync script, and the Kubernetes guide as its worked example. Run `/dual-engine-study <subject> [docs-dir]`.
17. `offload`: **(Custom)** Chat on the company account's token instead of your session's: `/offload --model fable --effort high <request>` runs the request in a headless worker in the same directory (same `CLAUDE.md`, settings, skills, MCP, memory), relays its answer, and keeps the conversation for follow-ups. Work the worker would do worse (a person needed mid-turn, claude.ai connectors/artifacts, interview skills) is done in your session without leaving offload, and the worker is told on its next turn. Guide (incl. an admin session driving an implement session): `knowledge/offload-guide.md`.

---

## 🔁 DevOps Pipeline (human-in-the-loop)

Beyond individual skills, eight of them chain into an end-to-end flow with a **human approval
gate at every step** — Claude never auto-advances and never runs `terraform apply`,
`ansible-playbook`, `git push`, or commits:

```
/spec-architect → /init-project → /iac-implement → [you apply] → /infra-review → /infra-document → /secret-scan
      G1               G2               G3              ↓             G4               G5               G6
                                                 /ansible-implement
                                                        G3b
                                                 /app-cicd  (in each server/client repo)
                                                        G3c
```

- **Stage 1 — `/spec-architect`**: co-design `docs/specs/<name>.spec.md` (Well-Architected + pricing).
- **Stage 2 — `/init-project`**: detect stack (reads the spec), generate `CLAUDE.md` + `.mcp.json`.
- **Stage 3 — `/iac-implement`** *(Terraform-only — an Ansible-only project skips it)*: reuse the
  custom module library (`MODULES.md`) → scaffold an environment → `fmt/validate/tflint/checkov/plan`.
- **Stage 3b — `/ansible-implement`** *(only when the stack has hosts to configure)*: turn a spec,
  runbook or bash script into an idempotent role → `yamllint/--syntax-check/ansible-lint` → a
  reviewed `--check --diff`. Terraform provisions, Ansible configures, so it runs after the apply.
- **Stage 3c — `/app-cicd`** *(in each application repo, once its infra exists)*: evaluate the tools
  for that repo (fit, what the org already runs, latest release and advisories, licence, first-run
  signal → `docs/cicd-decisions.md`), then install App CI (build/test, SAST, dependency scan, image
  scan before push, workflow audit — which tool does each job, and the date that was evaluated, is
  kept in one place: [`knowledge/templates/app-cicd/README.md` → *Tool choices*](knowledge/templates/app-cicd/README.md#tool-choices--the-evaluated-defaults-and-when-to-switch))
  and one CD workflow matched to the platform (ECS CodeDeploy blue/green, a GitOps repo for the
  cluster's existing Argo CD/Flux, S3 + CloudFront, or a Lambda version) over OIDC, SHA-pinned, verified with the
  tools CI runs. You wire GitHub and merge.
- **Stage 4 — `/infra-review`**: a parallel **Workflow**, stack-aware — Terraform gets
  `security-auditor` + `infra-reviewer` + `cost-optimizer`, Ansible gets `security-auditor` +
  `ansible-reviewer`, a mixed repo gets all four — synthesized into one severity-ranked go/no-go report.
- **Stage 5 — `/infra-document`**: generate a living `docs/infrastructure.md` + an AWS-grouped
  `docs/diagrams/infra.drawio` (stencil/geometry validator gate) + an auto-exported, vision-checked
  `infra.png`, derived from the as-built Terraform.
- **Stage 6 — `/secret-scan`**: tool-based secret gate before `git push` — installs a Betterleaks/
  Gitleaks pre-push hook + CI workflow and scans on demand (defense-in-depth, Layer 2 + 3).

**Detailed step-by-step guide (worked example, checklists, troubleshooting):**
**[`knowledge/pipeline-usage-guide.md`](knowledge/pipeline-usage-guide.md)**.
Quick reference map: [`knowledge/devops-workflow.md`](knowledge/devops-workflow.md).
Install the pipeline skills once per machine: see [`knowledge/setup-new-project.md`](knowledge/setup-new-project.md) §1.

---

## 🚀 How to Use

### Integrating into your project
To add this DevOps toolkit to any existing or new project, simply copy the `.claude/` directory over:

```bash
cp -r /path/to/claude-code-guideline/.claude /path/to/your-project/
```

Once copied, open your project directory and start the `claude` CLI. Type `/` built-in to view and invoke the newly installed skills.

### Advanced Usage Guides
For special cases using batch processing, CI/CD non-interactive integration, or working with parallel features, refer to the [Advanced Usage Guide](advanced-usage-guide.md).
