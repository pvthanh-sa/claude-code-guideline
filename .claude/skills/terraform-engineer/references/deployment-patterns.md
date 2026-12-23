# Deployment Patterns

## 1. Blue-Green Deployment with CodeDeploy

### Terraform Configuration
```hcl
# CodeDeploy Application
resource "aws_codedeploy_app" "this" {
  compute_platform = "ECS"
  name             = var.app_name
}

# Deployment Group
resource "aws_codedeploy_deployment_group" "this" {
  app_name               = aws_codedeploy_app.this.name
  deployment_group_name  = "${var.app_name}-dg"
  deployment_config_name = "CodeDeployDefault.ECSAllAtOnce"
  service_role_arn       = aws_iam_role.codedeploy.arn

  ecs_service {
    cluster_name = var.ecs_cluster_name
    service_name = var.ecs_service_name
  }

  blue_green_deployment_config {
    deployment_ready_option {
      action_on_timeout = "CONTINUE_DEPLOYMENT"
    }
    terminate_blue_instances_on_deployment_success {
      action                           = "TERMINATE"
      termination_wait_time_in_minutes = 5
    }
  }

  deployment_style {
    deployment_option = "WITH_TRAFFIC_CONTROL"
    deployment_type   = "BLUE_GREEN"
  }

  load_balancer_info {
    target_group_pair_info {
      prod_traffic_route {
        listener_arns = [var.listener_arn]
      }
      target_group {
        name = var.target_group_blue_name
      }
      target_group {
        name = var.target_group_green_name
      }
    }
  }
}
```

### AppSpec Template
```yaml
# codedeploy/appspec.yaml.tpl
version: 0.0
Resources:
  - TargetService:
      Type: AWS::ECS::Service
      Properties:
        TaskDefinition: "${task_definition_arn}"
        LoadBalancerInfo:
          ContainerName: "${container_name}"
          ContainerPort: ${container_port}
```

### ECS Service Lifecycle (Critical)
```hcl
resource "aws_ecs_service" "this" {
  # ... other config ...
  
  deployment_controller {
    type = "CODE_DEPLOY"
  }

  # CodeDeploy manages these fields — Terraform must not drift
  lifecycle {
    ignore_changes = [load_balancer, task_definition]
  }
}
```

## 2. Backend Pipeline (Django → ECR → ECS → CodeDeploy)

Pipeline: `CI → Setup → Build & Push → Deploy`

### Job Flow
```
PR opened/sync → CI (lint, type-check, Docker build cache)
PR merged      → CI → Setup (env) → Build (ECR) → Deploy (CodeDeploy blue-green)
Tag push (v*)  → CI → Setup (production) → Build (ECR) → Deploy (CodeDeploy blue-green)
Manual dispatch→ CI → Setup (selected env) → Build (ECR) → Deploy (CodeDeploy blue-green)
```

### Key Patterns from backend.yaml

**OIDC Authentication:**
```yaml
- name: Configure AWS credentials
  uses: aws-actions/configure-aws-credentials@v4
  with:
    role-to-assume: arn:aws:iam::${{ secrets.AWS_ACCOUNT_ID }}:role/${{ needs.setup.outputs.role_to_assume }}
    aws-region: ${{ vars.AWS_REGION }}
    role-session-name: GitHubActions-Backend-Build-${{ needs.setup.outputs.environment }}
```

**Environment Determination:**
```bash
case "$ENV" in
  "staging")    PREFIX="stg"  ;;
  "demo")       PREFIX="demo" ;;
  "production") PREFIX="prod" ;;
  "develop")    PREFIX="dev"  ;;
esac

echo "ecr_repository=${PREFIX}-app-server" >> $GITHUB_OUTPUT
echo "role_to_assume=${PREFIX}-app-github-oidc-role" >> $GITHUB_OUTPUT
echo "ecs_cluster=${PREFIX}-app-server" >> $GITHUB_OUTPUT
echo "ecs_service=${PREFIX}-app-server-service" >> $GITHUB_OUTPUT
```

**Deploy Flow:**
1. Get latest task definition from family (not service — respects Terraform updates)
2. Login to ECR
3. Update container image in task definition JSON
4. Register new task definition (preserves tags)
5. Download appspec template from S3
6. Update TaskDefinition ARN in appspec
7. Upload updated appspec to S3
8. Create CodeDeploy deployment
9. Wait for deployment to complete (timeout: 25min)

**Secret Masking Pattern:**
```yaml
# ECR Registry contains AWS Account ID — GitHub masks it
# Pass image tag separately, reconstruct URI in deploy job
echo "tag=${SHORT_SHA}" >> "$GITHUB_OUTPUT"  # Not full URI
```

## 3. Frontend Pipeline (Vue → S3 → CloudFront)

Pipeline: `CI → Setup → Build & Deploy`

### Job Flow
```
PR opened/sync → CI (lint)
PR merged      → CI → Setup (env) → Build & Deploy (S3 + CloudFront)
Tag push (v*)  → CI → Setup (production) → Build & Deploy (S3 + CloudFront)
```

### Key Patterns from frontend.yaml

**Build with Environment Variables:**
```yaml
- name: Build Vue application
  run: npm run build
  env:
    NODE_ENV: production
    VITE_BASE_URL_PATIENT: ${{ needs.setup.outputs.vite_base_url_patient }}
    VITE_BASE_URL_CLINIC: ${{ needs.setup.outputs.vite_base_url_clinic }}
    VITE_BASE_SOCKET_URL: ${{ needs.setup.outputs.vite_base_socket_url }}
```

**S3 Deploy + CloudFront Invalidation:**
```yaml
- name: Deploy to S3
  run: |
    aws s3 sync ./dist s3://${{ needs.setup.outputs.s3_bucket }}/ \
      --delete --no-progress

- name: Invalidate CloudFront cache
  run: |
    INVALIDATION_ID=$(aws cloudfront create-invalidation \
      --distribution-id ${{ needs.setup.outputs.cloudfront_id }} \
      --paths "/*" --query 'Invalidation.Id' --output text)
    aws cloudfront wait invalidation-completed \
      --distribution-id ${{ needs.setup.outputs.cloudfront_id }} \
      --id $INVALIDATION_ID
```

## 4. GitHub Actions OIDC (Terraform Module)

One deploy role per application repo **and environment**, trusted by one exact claim and holding
only what that target's pipeline does. The library module is fail-closed: `subject_claims` is
required (no wildcard, `StringEquals`), and the role has no permissions until the caller attaches
them.

```hcl
module "github_deploy_api" {
  source               = "../../modules/aws_oidc_with_github_actions"
  create_oidc_provider = false # one provider per account; only the first role creates it
  app_name             = local.app_name
  github_org           = "<org>"
  github_repositories  = ["<repo>"]
  subject_claims       = ["<sub prefix>:environment:${local.github_environment}"] # gh api repos/<org>/<repo>/actions/oidc/customization/sub --jq .sub_claim_prefix
  tags                 = local.tags
}

resource "aws_iam_role_policy" "github_deploy_api" {
  name   = "${local.app_name}-github-deploy"
  role   = module.github_deploy_api.iam_role_name
  policy = data.aws_iam_policy_document.github_deploy_api.json # the target's policy, below
}
```

The policy per target — ECS with CodeDeploy, GitOps, static site — is in
`knowledge/templates/app-cicd/README.md` → *IAM — least privilege per target*: ECR actions on the
app's repository ARN, CodeDeploy on its application and deployment group, `iam:PassRole` on the
app's two task roles, S3 and CloudFront on its own bucket and distribution. Never `Resource "*"`
except `ecr:GetAuthorizationToken` and the ECS task-definition actions that have no resource-level
permissions.

## 5. Scheduled ECS Tasks

Reference environment: `environments/scheduled_ecs_task_sample` in the module library.

```hcl
module "job" {
  source        = "../../modules/ecs_scheduled_task"
  app_name      = local.app_name
  ecr_image_uri = "${module.ecr.repository_url}:${var.image_commit_sha}" # or @sha256:…; never :latest
  container_secrets = [{ name = "DATABASE_PASSWORD", valueFrom = aws_secretsmanager_secret.db.arn }]
  task_execution_role_policy_arns = [aws_iam_policy.read_db_secret.arn]
  tags          = local.tags
}

module "job_schedule" {
  source                  = "../../modules/scheduled_task_eventbridge"
  app_name                = local.app_name
  schedule_expression     = "cron(0 9 * * ? *)" # UTC
  target_type             = "ecs"
  ecs_cluster_arn         = module.job.cluster_arn
  ecs_task_definition_arn = module.job.task_definition_arn
  ecs_pass_role_arns      = [module.job.task_role_arn, module.job.task_execution_role_arn]
  ecs_subnet_ids          = var.private_subnet_ids
  ecs_security_group_ids  = [aws_security_group.job.id]
  tags                    = local.tags
}
```

- **Release** = a new `image_commit_sha` (IMMUTABLE repository), planned and applied: Terraform owns
  the task definition, so the rule's target follows it. A job released several times a day is the
  case for CI registering revisions and updating the target instead — a different design.
- **Secrets** — the secret container only; the value is set out-of-band
  (`put-secret-value --secret-string file:///dev/stdin`), never through a tfvars variable.

### Monitoring Pattern
```hcl
# Alert if the rule stopped firing (heartbeat), and on failed invocations
module "job_schedule_alarms" {
  source                        = "../../modules/cloudwatch_alarm_eventbridge"
  app_name                      = local.app_name
  rule_name                     = module.job_schedule.rule_name
  chatbot_alert_sns_topic_arn   = module.chatbot_slack.chatbot_sns_topic_arn
  enable_invocations_monitoring = true
  invocations_low_period        = 7200 # at least twice the schedule interval
}

# Alert on error lines in the task's log, CPU and memory
module "job_alarms" {
  source                      = "../../modules/cloudwatch_alarm_ecs_scheduled_task"
  app_name                    = local.app_name
  cluster_name                = module.job.cluster_name
  log_group_name              = module.job.log_group_name
  chatbot_alert_sns_topic_arn = module.chatbot_slack.chatbot_sns_topic_arn
}
```

## 6. Container Definition Template

### Template File Pattern
```json
// container_definitions/server-task-def.json.tpl
[
  {
    "name": "${container_name}",
    "image": "${ecr_image_uri}",
    "essential": true,
    "portMappings": [
      {
        "containerPort": ${container_port},
        "protocol": "tcp"
      }
    ],
    "logConfiguration": {
      "logDriver": "awslogs",
      "options": {
        "awslogs-group": "/ecs/${app_name}",
        "awslogs-region": "${aws_region}",
        "awslogs-stream-prefix": "ecs"
      }
    },
    "environment": [],
    "secrets": []
  }
]
```

### Usage in Task Definition
```hcl
container_definitions = templatefile(
  "${path.module}/container_definitions/server-task-def.json.tpl",
  {
    container_name = var.container_names[0]
    container_port = var.container_port
    app_name       = var.app_name
    aws_region     = var.region
    ecr_image_uri  = var.ecr_image_uri
  }
)
```

## 7. RDS Password Rotation + Deployment Rollout

### Flow
1. Secrets Manager rotates RDS password (Lambda)
2. Rotation success triggers SNS notification
3. Rollout Lambda creates new CodeDeploy deployment with latest appspec
4. ECS tasks restart with new credentials from Secrets Manager

```hcl
module "rds_rotation" {
  source     = "../../modules/rds_secret_rotation"
  app_name   = var.app_name
  secret_arn = module.rds.secret_arn
  # ...
}

module "rotation_rollout" {
  source             = "../../modules/rds_rotation_rollout"
  app_name           = var.app_name
  ecs_cluster        = module.ecs_cluster.cluster_name
  ecs_service        = module.ecs.service_name
  secret_arn         = module.rds.secret_arn
  code_deploy_bucket = var.code_deploy_bucket
}
```

## 8. Concurrency & Safety Patterns

### GitHub Actions Concurrency
```yaml
# CI — safe to cancel on new push
concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true

# Deploy — never cancel mid-deployment
concurrency:
  group: deploy-${{ needs.setup.outputs.environment }}
  cancel-in-progress: false
```

### GitHub Step Summary
```yaml
- name: Deployment Summary
  if: always()
  run: |
    echo "## Deployment Summary" >> $GITHUB_STEP_SUMMARY
    echo "| Setting | Value |" >> $GITHUB_STEP_SUMMARY
    echo "|---------|-------|" >> $GITHUB_STEP_SUMMARY
    echo "| Environment | \`${{ needs.setup.outputs.environment }}\` |" >> $GITHUB_STEP_SUMMARY
    echo "| Deployment ID | \`${{ steps.create-deployment.outputs.deployment_id }}\` |" >> $GITHUB_STEP_SUMMARY
```
