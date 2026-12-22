---
name: iac-implement
description: 'Stage 3 of the DevOps pipeline. Turn an approved spec into Terraform by REUSING the custom module library (custom-infrastructure = golden source; standalone projects vendor copies in, edit-upstream-then-recopy) and authoring new standalone/reusable modules when the library lacks one (kept project-local unless you promote them). Generates/reads a MODULES.md catalog, scaffolds an environment directory following the tokyo-dev convention, runs the validate chain, and STOPS at human gate G3 with `terraform plan` — never applies.'
disable-model-invocation: true
allowed-tools: Read, Glob, Grep, Bash, Write
argument-hint: '[spec-path] [target-env-dir]'
---

# IaC Implement — Stage 3 (Terraform from spec)

Implement the approved spec as IaC by **composing existing modules**, not by writing resources
from scratch. (This workflow targets Terraform; the steps below are Terraform-specific.)

> **Defer to the project's specialist skills — don't hardcode.** This project may have
> domain-specialist skills installed under `.claude/skills/` (model-invocable). Detect the IaC
> tool + stack from the spec/project and lean on whichever matches: `terraform-engineer` for
> Terraform, `kubernetes-specialist` for K8s, `postgres-pro` for DB tuning, `devops-engineer` for
> CI/CD, etc. Let context choose — never assume a tool the project doesn't use (e.g. if the spec
> is Ansible-based, don't pull in `terraform-engineer`). If no specialist matches, proceed with
> general best practices and the applicable `rules/` (auto-applied by file glob).

> **Human gate G3:** This skill ends at `terraform plan` and **STOPS**. It NEVER runs
> `terraform apply` (also blocked by `settings.json`) and never commits. Hand the plan back
> for the human to review and apply.

> **Module sourcing — `custom-infrastructure` is the golden source.** Two layouts exist; detect
> which one the target dir implies (ask if unclear):
> - **(A) Env inside the library** (target is `…/custom-infrastructure/environments/<env>`):
>   source modules in place via relative path (`../../modules/<name>`). No copying.
> - **(B) Standalone project repo** (target is its own repo, e.g. `voteapp_2025`,
>   `extracting-namecard-infrastructure` — has its own `modules/`): **vendor (copy)** the chosen
>   modules from the library into the project's local `modules/<name>` and source them locally
>   (`../modules/<name>` or `../../modules/<name>`, matching the project's depth). This matches
>   how the user's standalone repos actually work.
>
> **Golden-source rule (layout B):** if a vendored module needs changes, edit it **upstream first**
> at `$LIB/modules/<name>`, re-validate there, *then* re-copy into the project. Do **not** edit the
> project's copy in isolation — that silently forks it from the library and the fix never flows back.
> The only exception is a deliberate project-specific divergence; mark it clearly (provenance note
> below) and tell the user it is now a fork.

**Arguments:** `$ARGUMENTS` → first token = spec path (e.g. `docs/specs/api.spec.md`),
second token = target environment dir (e.g. `environments/tokyo-dev`). Ask if missing.

---

## Phase 0: Load inputs & the module library

1. Read the spec file. If it's still `Status: Draft` (not approved at G1), confirm with the
   user before continuing.
2. The custom module library must be readable. Check for it:

```bash
# Path comes from the TF_MODULE_LIB env var (no hardcoded default). Set it once per machine
# (Guide §1.3). If unset, stop and ask the user to export it.
LIB="$TF_MODULE_LIB"
if [ -z "$LIB" ]; then
  echo "ERROR: TF_MODULE_LIB is not set — export it first (Guide §1.3), e.g.:"
  echo '  export TF_MODULE_LIB="$HOME/path/to/custom-infrastructure"'
  exit 1
fi
if [ -d "$LIB/modules" ]; then echo "library: $LIB"; else echo "NOT LOADED ($LIB)"; fi
```

   If `NOT LOADED`, stop and ask the user to `/add-dir` the library — the path echoed above as
   `$LIB` (i.e. wherever `$TF_MODULE_LIB` points on this machine):
   `/add-dir <the $LIB path>`
   (optionally also a reference env, e.g. `.../new-clinic-infrastructure/environments/tokyo-dev`).

## Phase 1: Module catalog — read or (re)generate `MODULES.md`

The catalog lives at `$LIB/MODULES.md`. Generate it if missing or stale, else read it.

```bash
# stale if any module dir is newer than the catalog, or catalog is absent
if [ ! -f "$LIB/MODULES.md" ] || [ -n "$(find "$LIB/modules" -maxdepth 2 -newer "$LIB/MODULES.md" 2>/dev/null | head -1)" ]; then
  echo "REGENERATE"
else
  echo "FRESH"
fi
ls -1 "$LIB/modules"   # the list of modules
```

If `REGENERATE`: for each `modules/<name>/`, read its `variables.tf` (required inputs — those
without a `default`) and `outputs.tf` (output names), infer purpose from the directory name and
`main.tf` resources, and find an example usage under `$LIB/environments/*/main.tf` if present.
**Preserve any hand-maintained content** — if the old catalog has annotations outside the table
(e.g. an "(external repo)" marker or a Notes section), carry them over verbatim; a regenerate
must never silently drop human context (it did once — 2026-07 E2E run, item F).
Then **write `$LIB/MODULES.md`** as a table:

```markdown
# Custom Terraform Module Catalog
> Auto-generated by /iac-implement. Refresh: delete this file and re-run, or it regenerates when a module changes.

| Module | Purpose | Required inputs | Key outputs | Used in env (example) |
|--------|----------|-----------------|-------------|--------------------|
| network | VPC + public/private subnets + NAT | name, cidr, azs | vpc_id, private_subnet_ids | tokyo-dev |
| alb     | Application Load Balancer + SG      | app_name, vpc_id, subnets | alb_arn, dns_name | tokyo-dev |
| ecs / ecs_cluster | Fargate service + cluster | app_name, image, vpc_id | service_name, task_role_arn | tokyo-dev |
| rds     | Aurora/RDS + Secrets Manager        | app_name, engine, subnets | endpoint, secret_arn | tokyo-dev |
| ...     | (one row per module under modules/) | | | |
```

Cover **every** module dir (the library has ~36: `network`, `vpc-endpoints-network`,
`alb`, `nlb`, `ecs`, `ecs_cluster`, `rds`, `rds_secret_rotation`, `elasticache_server_based`,
`elasticache_serverless`, `acm`, `internal_acm`, `cloudfront`, `s3_frontend`, `s3_backend_storage`,
`s3_api_assets`, `ecr_private_registry`, `codedeploy`, `waf_standard`, `waf_monitoring`,
`iam_role`, `aws_oidc_with_github_actions`, `client_VPN_endpoints`, `bastion_host`,
`cloudwatch_alarm_*`, `alert_email`, `chatbot_slack`, `ses`, `lightsail*`, …). Do not silently
drop modules — list them all.

## Phase 2: Map spec → modules + decide sourcing layout

> **Mandatory pattern — CloudFront origin mTLS.** If the spec wires **CloudFront → an origin you
> control** (ALB / custom origin), the implementation MUST include **origin mTLS**: the `cloudfront`
> module with `origin_client_certificate_arn` set, **and** the origin's ALB listener running
> `mutual_authentication { mode = "verify" }` against a trust store (CA bundle in S3). A CloudFront
> prefix list or shared-secret header alone is NOT sufficient (the CloudFront IP ranges are shared
> across all AWS accounts). The client cert is imported out-of-band to ACM **us-east-1** (never minted
> in Terraform — keep the key out of state) and passed in as a variable. Exceptions: S3 origins → OAC;
> in-VPC origins → VPC origins/PrivateLink. If the spec omitted it, flag it before scaffolding rather
> than building an origin that's reachable by bypassing CloudFront.

1. Build the implementation plan: for each component in the spec's §3/§8, prefer an **existing**
   library module. The library does **not** cover everything, so authoring a new module is a
   **normal, expected** outcome — not a failure. For each gap, briefly tell the user the plan
   ("no library module for X → I'll author a new reusable module `x`") and proceed unless they'd
   rather (a) adjust the design to fit an existing module. Don't silently reshape a component just
   to avoid a new module. **New modules live in the project's local `modules/<name>` and are NOT
   promoted back to `custom-infrastructure`** — that only happens later, on your explicit request
   (then it follows the golden-source flow). Author them per Phase 2.6.
2. Decide the **sourcing layout** (see the "Module sourcing" callout above): **(A)** env inside the
   library, or **(B)** standalone project that vendors copies. Infer from the target path; confirm
   with the user. This determines the `source =` paths and whether Phase 2.5 runs.

## Phase 2.5: Vendor modules into the project (layout B only)

Skip for layout A. For a standalone project, **copy** each chosen module from the library into the
project, preserving the directory name, then stamp a provenance header so the copy is traceable
back to the golden source:

```bash
SRC="$LIB/modules/<name>"
DST="<project-root>/modules/<name>"
mkdir -p "$DST" && cp -R "$SRC/." "$DST/"
# provenance: which library version this copy came from
REF="$(git -C "$LIB" rev-parse --short HEAD 2>/dev/null || echo 'unversioned')"
printf '# vendored from custom-infrastructure/modules/%s @ %s on %s — edit UPSTREAM first, then re-copy\n' \
  "<name>" "$REF" "$(date +%F)" >> "$DST/.provenance"
```

Record the same `module @ ref @ date` line per vendored module in the project's `MODULES.md`
(create a short "Vendored modules" section) so a future session knows the source revision and the
golden-source rule. Never modify a vendored module in place — edit `$LIB/modules/<name>` and re-copy.

## Phase 2.6: Author a new module (when the library lacks one)

Write it at `<project-root>/modules/<name>/` (project-local; not in `custom-infrastructure`). Design
it as a **standalone, reusable** unit — assume it'll be reused in unrelated stacks later, so bake in
no environment- or project-specific values. Model it on existing library modules for consistency and
honor `.claude/rules/terraform.md`.

**Module-design checklist:**
- **Single responsibility** — one logical component (e.g. "an SQS queue + its DLQ + alarms"), not a
  grab-bag. If it does two unrelated things, split it.
- **Standard files**: `versions.tf` (only `terraform`/`required_providers` — **never** a `provider`
  block; the caller configures providers), `variables.tf`, `main.tf`, `outputs.tf`, plus `data.tf` /
  `locals.tf` if needed, and a short `README.md` (purpose + usage example + inputs/outputs).
- **Fully parameterized** — no hardcoded names, regions, account IDs, CIDRs, ARNs, or env names.
  Everything env-specific is an input. The caller passes identifiers in (e.g. `vpc_id`,
  `subnet_ids`); avoid reaching out via `data` sources for things the caller should own.
- **Variables**: every var has `description` + `type`; constrained vars get a `validation` block;
  safe defaults where sensible; booleans prefixed `enable_` / `create_` to make resources optional
  (`for_each`/`count` gated on them). Use `for_each` over `count` unless ordering matters.
- **Outputs**: expose everything a caller might wire downstream, each with a `description`;
  `sensitive = true` for secrets.
- **Naming & tags**: derive names from an input prefix (`${var.app_name}-<resource-type>`); tag via
  `merge(var.tags, { Name = "...", ManagedBy = "Terraform" })`. IAM via
  `data.aws_iam_policy_document`, never inline JSON. `dynamic` blocks for optional nested config.
- **Self-contained**: no backend/state config, no reference to a specific environment. It should
  `terraform validate` in isolation.
- Catalog it in the project's `MODULES.md` under a **"New modules (project-local)"** section so it's
  discoverable, and note it's a candidate to promote upstream later if it proves broadly useful.

If — and only if — the user asks to promote a new module into the shared library, copy it to
`$LIB/modules/<name>`, re-validate there, and from then on treat the library as the golden source.

## Phase 3: Scaffold the environment directory

Create the target env dir following the **tokyo-dev convention** (`.claude/rules/terraform.md`
§File Structure for environments). Generate these files:

- `versions.tf` — `required_version`, pinned providers (`aws >= …`, plus `awscc`/`tls`/`random`
  as needed)
- `providers.tf` — default region+profile provider **and** a `us-east-1` alias
  (`aws.virginia`) for CloudFront/ACM
- `backend.tf` — S3 backend, `use_lockfile = true`, `key = "<env>/terraform.tfstate"`
- `locals.tf` — centralized `tags` map (`merge` base), account id from `data.aws_caller_identity`
- `data.tf` — `aws_caller_identity`, AZs, any lookups
- `variables.tf` — every var has `description` + `type`; constrained vars get `validation`
- `main.tf` — module blocks via **relative source** pointing at the layout chosen in Phase 2:
  layout A → `../../modules/<name>` (library in place); layout B → the project's **vendored** copy
  (`../modules/<name>` or `../../modules/<name>`, matching the repo's depth — never reach back into
  `custom-infrastructure`). Instance prefix `${var.environment}-${var.app_name}`, `tags = local.tags`,
  wiring outputs between modules
- `terraform.tfvars` — concrete values from the spec (NO secrets — those go to Secrets Manager/SSM)
- `outputs.tf` — key outputs

Honor all conventions: naming `${var.app_name}-<resource-type>`, tagging
`merge(var.tags, { Name = "...", ManagedBy = "Terraform" })`, `for_each` over `count`,
`data.aws_iam_policy_document` for IAM, `sensitive = true` for secret outputs.

### Deploy roles for application repos (spec §8.2)

When the spec lists app repos (§8.2), create their deploy identity **in this apply**, so onboarding
an app does not need a second plan/apply after `/app-cicd`. Write `github-deploy.tf` in the
environment directory with, per app repo:

- `module "aws_oidc_with_github_actions"` (one per app; `create_oidc_provider = false` on all but the
  first role in the account) with `subject_claims = ["<sub prefix>:environment:<this env>"]`, the prefix
  from §8.2. **Never derive it from the repo's name:** a repo created, renamed or transferred after
  2026-07-15 issues `repo:<org>@<org-id>/<repo>@<repo-id>`, and a wrong prefix is a role nobody can
  assume. Missing from the spec → ask for the output of
  `gh api repos/<org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix`.
  The module is fail-closed: `subject_claims` is required and exact (`StringEquals`; `*`, `?`, an
  empty list or a repo outside `github_repositories` fail the plan), and the role holds no
  permissions until you attach them. Leave `attach_default_permissions_policy` at its `false`
  default — `true` is a lab-only `Resource: "*"` policy over ECR/ECS/CodeDeploy/S3/CloudFront, S3
  write/delete on every bucket (Terraform state included).
- the target's least-privilege policy from `knowledge/templates/app-cicd/README.md` → *IAM — least
  privilege per target*, built with `data.aws_iam_policy_document` and attached to the module's
  `iam_role_name`. CodeDeploy actions scoped to `application:<app>` / `deploymentgroup:<app>/<dg>`;
  `s3:PutObject` on the rotation AppSpec key only where `rds_rotation_rollout` is deployed.
- one output, `app_deploy_contract`, that Stage 3c loads into the app repo's GitHub Environment in
  one command (kit README → *GitHub setup*, step 2): a map keyed by `org/repo`, each value the
  **non-sensitive** variables of README → *Terraform → GitHub Environment*. Nothing that embeds the
  account ID goes in it — `AWS_ACCOUNT_ID` and `APP_SECRETS_ARN` stay secrets, set separately:

  ```hcl
  # environments/<env>/github-deploy.tf
  output "app_deploy_contract" {
    description = "GitHub Environment variables per app repo for this environment (non-sensitive) — loaded by the app-cicd README's step 2"
    value = {
      "<org>/<api-repo>" = {                    # target ecs
        AWS_REGION                  = var.region
        AWS_DEPLOY_ROLE_NAME        = module.github_deploy_api.iam_role_name
        ECR_REPOSITORY              = regex("^[^/]+/(.+)$", module.ecr_api.repository_url)[0]   # name only — the URL carries the account ID
        ECS_CLUSTER                 = module.ecs_cluster.cluster_name
        ECS_SERVICE                 = module.ecs_api.service_name
        ECS_TASK_FAMILY             = module.ecs_api.task_definition_family
        CONTAINER_NAME              = local.api_container_name   # the values you passed the modules:
        CONTAINER_PORT              = local.api_container_port   # `ecs` and `codedeploy` do not output them
        CODEDEPLOY_APPLICATION      = local.api_app_name
        CODEDEPLOY_DEPLOYMENT_GROUP = "${local.api_app_name}-dg"
      }
      "<org>/<web-repo>" = {                    # target static
        AWS_REGION                 = var.region
        AWS_DEPLOY_ROLE_NAME       = module.github_deploy_web.iam_role_name
        S3_BUCKET                  = module.s3_frontend.bucket_name
        CLOUDFRONT_DISTRIBUTION_ID = module.s3_frontend.cloudfront_distribution_id
      }
    }
  }
  ```

  Use the real output names of the modules you called (check each module's `outputs.tf`); an output a
  module does not have is a local holding the value you passed it, never a guess.

The targets themselves, for the same §8.2 rows:

- **static** → `s3_frontend` with `routing_mode = "spa"` (`"nextjs"` for a Next.js static export) and
  `spa_mode = false`: the router serves the routes, and a missing asset stays a 404 instead of
  `index.html` with a 200. `spa_mode = true` only when the app has routes whose last segment holds a
  dot — say why in the spec.
- **ecs, production** → `codedeploy` with `alarm_names` (the service's target-group 5xx and
  unhealthy-host alarms) and `termination_wait_time_in_minutes = 15`, so a release that starts failing
  is rolled back by CodeDeploy rather than reported by the pipeline afterwards. Labs keep the defaults.
  Leave `appspec_retention_days` at `null` wherever `rds_rotation_rollout` reads the AppSpec.

Spec §8.2 empty or absent → no deploy roles; say so in the G3 report. An app added later is a new
§8.2 row and a normal G3 plan.

## Phase 3.5: Install the CI security gate (defense-in-depth)

The local validate chain (Phase 4) is **Layer 2** — it only runs when a human runs this skill.
Production also enforces it **server-side on every PR** (Layer 3), so nothing merges unscanned. Install
(or drift-refresh) the IaC CI workflow from the template, resolving it via the symlinked skill
(`readlink -f`, same mechanism as `/secret-scan`):

```bash
SK="$(readlink -f "${CLAUDE_SKILL_DIR:-$HOME/.claude/skills/iac-implement}" 2>/dev/null)"
GUIDELINE="$(dirname "$(dirname "$(dirname "$SK")")")"
TPL="$GUIDELINE/knowledge/templates/iac-scan/iac-scan.yml"
# GUARD: a copied-not-symlinked skill (or moved repo) resolves $GUIDELINE wrong → $TPL absent →
# a raw "cp: cannot stat" with the CI gate silently never installed. Stop with a clear cause.
test -f "$TPL" || {
  echo "ERROR: CI template not found at '$TPL' (guideline resolved from '$SK')."
  echo "  /iac-implement must be SYMLINKED from the guideline repo, not copied (Guide §1.1)."
  exit 1
}
mkdir -p .github/workflows
DST=.github/workflows/iac-scan.yml
if [ ! -f "$DST" ]; then cp "$TPL" "$DST"; echo "created  $DST";
elif ! cmp -s "$TPL" "$DST"; then cp "$TPL" "$DST"; echo "refreshed $DST (was stale vs template)";
else echo "ok       $DST (current)"; fi
```

It runs `fmt → validate → tflint → Checkov (report) → Trivy config (blocks on HIGH/CRITICAL; the tree,
then each root with its own tfvars)` on every PR and push to main, uploading SARIF to the Security tab (details + tuning: `$GUIDELINE/knowledge/templates/iac-scan/README.md`).
Tell the user to mark its check — named `fmt / validate / lint / misconfig`, the job name, not the file name — **Required** in branch protection. It's tracked — commit it
with the IaC (the user controls when). This complements the secret-scan CI gate (Stage 6), not replaces it.

## Phase 4: Validate chain (per terraform.md)

Run, in order, and report each result. **terraform is a hard dependency** — preflight it so a
missing binary fails clearly instead of cascading `command not found` through every step:

```bash
command -v terraform >/dev/null || { echo "ERROR: terraform not on PATH — install it before /iac-implement"; exit 1; }
terraform fmt -recursive
terraform init -backend=false   # validate without touching remote state
terraform validate

# A scanner that is not installed is a FAILED gate, not a skipped one: G3 is where the change is
# approved and applied, and the CI gate only runs later, on a push. Test presence by RUNNING the tool.
fail=0
for tool in tflint checkov trivy; do
  "$tool" --version >/dev/null 2>&1 || { echo "FAIL: $tool does not run — install it (Guide §1.0) and re-run"; fail=1; }
done
[ "$fail" = 0 ] || exit 1
tflint --recursive --format compact --minimum-failure-severity=error || fail=1   # errors block (matches CI)
checkov -d . --quiet --soft-fail                                                # report-only (matches CI)
# Trivy blocks on HIGH/CRITICAL, exactly as CI (iac-scan.yml step 5): each Terraform root with ITS OWN
# tfvars and ITS OWN exceptions (<root>/.trivyignore.yaml), then the rest of the tree. Without
# --tf-vars Trivy evaluates variable defaults only and misses e.g. 0.0.0.0/0 set in terraform.tfvars.
empty=$(mktemp --suffix=.yaml); printf 'misconfigurations: []\n' > "$empty"
ignore_for() { if [ -f "$1/.trivyignore.yaml" ]; then echo "$1/.trivyignore.yaml"; else echo "$empty"; fi; }
[ -f .trivyignore ] && { echo "FAIL: .trivyignore applies to every environment — move each entry to <root>/.trivyignore.yaml"; fail=1; }
# Every exception entry: a statement and an expired_at at most a year out — checked per entry on the
# parsed YAML, the same checks as iac-scan.yml step 5. Anything else in the file fails.
python3 -c 'import yaml' 2>/dev/null || { echo "FAIL: PyYAML missing — pip install pyyaml (or dnf/apt install python3-yaml)"; fail=1; }
validator=$(mktemp --suffix=.py)
cat > "$validator" <<'PY'
import datetime, sys, yaml
bad = False
def err(f, msg):
    global bad
    bad = True
    print(f"FAIL: {f}: {msg}")
for f in sys.argv[1:]:
    try:
        doc = yaml.safe_load(open(f, encoding="utf-8")) or {}
    except yaml.YAMLError as e:
        err(f, f"not valid YAML: {e}".replace("\n", " ")); continue
    if not isinstance(doc, dict) or set(doc) - {"misconfigurations"}:
        err(f, "only a misconfigurations: list belongs in a Terraform exception file"); continue
    entries = doc.get("misconfigurations") or []
    if not isinstance(entries, list):
        err(f, "misconfigurations: must be a list"); continue
    for i, e in enumerate(entries, 1):
        if not isinstance(e, dict) or not str(e.get("id") or "").strip():
            err(f, f"entry {i} has no id"); continue
        name = e["id"]
        if set(e) - {"id", "statement", "expired_at", "paths"}:
            err(f, f"{name}: unexpected keys {sorted(set(e) - {'id', 'statement', 'expired_at', 'paths'})}")
        if not str(e.get("statement") or "").strip():
            err(f, f"{name}: needs statement: — why the risk is accepted")
        exp = e.get("expired_at")
        if isinstance(exp, str):
            try:
                exp = datetime.date.fromisoformat(exp)
            except ValueError:
                exp = None
        if not isinstance(exp, datetime.date):
            err(f, f"{name}: needs expired_at: YYYY-MM-DD — when it is looked at again")
        elif exp > datetime.date.today() + datetime.timedelta(days=366):
            err(f, f"{name}: expired_at {exp} is more than a year out — re-approve yearly")
sys.exit(1 if bad else 0)
PY
find . -name .trivyignore.yaml -not -path '*/.terraform/*' -print0 | xargs -0 -r python3 "$validator" || fail=1
roots=$(grep -rlE '^[[:space:]]*(provider[[:space:]]+"|backend[[:space:]]+")' --include='*.tf' . \
          | grep -v '/\.terraform/' | xargs -r -n1 dirname | sed 's|^\./||' | sort -u)
skip=(); for d in $roots; do [ "$d" = . ] || skip+=(--skip-dirs "$d"); done
trivy config --quiet --severity HIGH,CRITICAL --exit-code 1 \
  --misconfig-scanners terraform,dockerfile,kubernetes,helm,cloudformation,azure-arm \
  --ignorefile "$(ignore_for .)" "${skip[@]}" . || fail=1
for d in $roots; do
  args=(); for f in "$d/terraform.tfvars" "$d"/*.auto.tfvars; do [ -f "$f" ] && args+=(--tf-vars "$f"); done
  trivy config --quiet --severity HIGH,CRITICAL --exit-code 1 \
    --misconfig-scanners terraform,dockerfile,kubernetes,helm,cloudformation,azure-arm \
    --ignorefile "$(ignore_for "$d")" "${args[@]}" "$d" || fail=1   # a manifest inside a root too
done
[ "$fail" = 0 ] && echo "LOCAL GATE: PASS" || echo "LOCAL GATE: FAIL — fix the findings above before the plan"
```

Run **both** Checkov and Trivy — their rulesets differ, so each catches misconfigs the other misses
(this is the production norm). Report counts from each. A **tflint error or a Trivy HIGH/CRITICAL is a
hard stop**: fix it (or record a spec-justified exception, below) and re-run — do not
present G3 with a red local gate, because the human applies from G3 and CI only sees the change
after that. Checkov stays report-only (it has no severity threshold), its counts in the report.

**Suppressing a Trivy finding — scope it to THIS environment.** When a HIGH/CRITICAL finding is a
deliberate, spec-recorded decision (e.g. SSE-S3 not CMK, no-WAF lab), add an entry to that Terraform
root's own `<root>/.trivyignore.yaml` — `id`, `statement` (the reason, citing the spec section `§5` /
`§9a`) and `expired_at` (when it is looked at again, at most a year out; Trivy stops honouring it
after that date). The gate fails an entry missing either field, a key it does not know, and a
repo-wide `.trivyignore`: Trivy applies that one
to every environment, so a lab exception would silence production. A finding outside any root
(a Dockerfile, a shared module on its defaults) goes in `.trivyignore.yaml` at the repo root, with
`paths:` relative to it.

```yaml
# environments/lab/.trivyignore.yaml
misconfigurations:
  - id: AWS-0107
    statement: "lab only — SSH from the office range; spec §9a"
    expired_at: 2027-06-30
```

**Never copy another project's exception file wholesale** — inherited entries either suppress
rules for resources this project doesn't have (dead, misleading) or, worse, silently suppress a
*real* finding the sibling accepted but this project shouldn't. Start empty, add only what actually
fires here, and **re-run `trivy config` after editing it** to confirm the gate is still green (an
over-broad suppression hides regressions; an over-narrow one re-surfaces an accepted risk as a block).

Then, only if the user confirms backend/credentials are ready:

```bash
terraform init
terraform plan -out=tfplan
```

**IAM policy validation (AWS-native, complements checkov)** — run when the change defines IAM
policies. `checkov` catches misconfig patterns; AWS **Access Analyzer** `validate-policy` adds
grammar + best-practice + overly-permissive findings that linters miss. Best-effort (needs AWS
creds; skip cleanly if unavailable):

```bash
# Only if IAM policies are present in this env
if grep -rqE 'aws_iam_policy|aws_iam_role_policy|aws_iam_policy_document|assume_role_policy' . --include=*.tf; then
  terraform show -json tfplan > tfplan.json 2>/dev/null || true
  # Extract each rendered policy document from the plan and validate it. For every IAM policy /
  # assume-role / resource policy JSON found, run (IDENTITY_POLICY or RESOURCE_POLICY as appropriate):
  #   aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY \
  #     --policy-document file://<policy>.json --query 'findings[].{type:findingType,detail:findingDetails}'
  # Surface every SECURITY_WARNING / ERROR / WARNING (e.g. wildcard "*" action/resource, missing
  # conditions). Treat ERROR/SECURITY_WARNING as must-fix; fold into the G3 report. || true on failure.
  rm -f tfplan.json
fi
```

> If creds aren't available at G3, defer this to G4 — `/infra-review`'s `security-auditor` also flags
> IAM least-privilege issues. Access Analyzer here is the *deterministic* complement (tool, not AI).
>
> **Greenfield caveat (2026-07 E2E finding):** on a first apply, inline policies that reference
> not-yet-created resources are **unknown in `tfplan.json`** — only assume-role documents render, and
> validating those as RESOURCE_POLICY false-positives ("add a Resource element"; trust policies have
> none by design). So: skip trust policies here, and validate the **live** role policies right after
> apply instead (`aws iam get-role-policy` → `validate-policy --policy-type IDENTITY_POLICY`) — see
> the guide's "After G3: apply → verify → teardown".

(The PostToolUse hook already auto-runs `terraform fmt` on edited `.tf` files.)


## Re-running after an interrupted session

This skill writes across several phases, so a session that runs out of budget leaves a **partial
tree that looks finished** — the failure mode is not lost work, it is work that appears complete.

**Re-running is safe and is the intended recovery.** Every file this skill produces is written from
the spec plus the source of truth, so a second pass regenerates the same content; it does not append,
merge, or accumulate. What it will NOT do is notice that a half-written file is half-written, so:

```bash
# Newest last: the tail is what the interrupted session was writing when it stopped.
# No -newermt here. A RELATIVE timestamp for it is GNU-find-only, and `bfs` -- a common drop-in
# replacement -- rejects it and returns NOTHING, which reads as "nothing written recently": the
# exact opposite of the truth, on the one command you are using to find the truncated file.
find environments/ modules/ -type f -printf '%TY-%Tm-%Td %TH:%TM  %p\n' 2>/dev/null | sort | tail -20
```

Before re-running, check the last thing the interrupted session was writing and **delete that file**
rather than trusting it. A truncated .tf file parses fine and fails much later, somewhere else.

**Hand-edits survive nothing.** If you changed a generated file by hand, a re-run overwrites it —
move the change into the source of truth (the spec, or the script being ported) first, or the next
run silently reverts it.

## Phase 5: STOP at Gate G3

```
## Terraform ready for review (G3)

### Sourcing layout: A (in-library) | B (standalone, vendored copies)
### Reused modules:
- network, alb, ecs, rds, ... (layout B: vendored into ./modules/ @ <lib-ref> — edit upstream first to change)
### New modules (if any): [name + reason — project-local under ./modules/, designed reusable; say the word to promote upstream]

### Validate chain (local — Layer 2):
- fmt ✓  validate ✓  tflint [0 errors]  checkov [n failed — report only]  trivy config [0 HIGH/CRIT, tree + per-root tfvars]  [IAM Access Analyzer: n findings | n/a]
### Deploy roles (spec §8.2): [per app repo: role, trust `<sub prefix>:environment:<env>`, policy] | none — §8.2 empty
[production role included → remind: the `v*` tag ruleset and the `production` environment's `v*`-only policy come BEFORE this apply]
### CI gate (Layer 3): .github/workflows/iac-scan.yml [installed/refreshed/current] — mark its check Required in branch protection

### terraform plan: [summary: +X / ~Y / -Z resources]

---
👉 Review the plan above. Once approved:
   - `terraform apply tfplan`  (you run it — I do NOT auto-apply)
   - or review first: `/infra-review <env-dir>`
👉 Production / an environment others depend on — apply only from merged main (devops-workflow Step 3):
   git fetch origin && test -z "$(git status --porcelain)" && \
     test "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" && \
     terraform plan -out=tfplan && terraform apply tfplan
   A lab may be applied before the push; its PR comes before its next apply.
👉 After apply, if §8.2 lists app repos — Stage 3c, in EACH app repo, its own session:
   cd <app-repo> && claude
   /app-cicd --infra <absolute path of this env dir>
```

List the §8.2 repos by name in that block, with the real env-dir path. Nothing else starts Stage 3c:
it runs in another repo, and only the human can invoke it.

**Do not run `terraform apply`. Do not commit.** Wait for the human.
