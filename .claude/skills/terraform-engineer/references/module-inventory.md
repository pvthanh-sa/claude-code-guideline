# Module Inventory

Reference: `custom-infrastructure/modules/` (the catalog with every module is the library's `MODULES.md`)

---

## 1. Network & Connectivity

### network
**Purpose:** VPC with multi-tier subnets, NAT gateways, route tables, and VPC endpoints.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_cidr`, `azs`, `public_subnets`, `private_subnets`, `database_subnets`, `elasticache_subnets`, `intra_subnets` | `vpc_id`, `public_subnet_ids`, `private_subnet_ids`, `database_subnet_ids`, `nat_gateway_ips` |
| `single_nat_gateway`, `one_nat_gateway_per_az`, `enable_dns_hostnames` | `elasticache_subnet_ids`, `intra_subnet_ids`, `default_security_group_id` |

```hcl
module "network" {
  source           = "../../modules/network"
  app_name         = var.app_name
  vpc_cidr         = "10.22.0.0/16"
  azs_name         = ["a", "c", "d"]
  aws_region       = var.region
  public_subnets   = ["10.22.1.0/24", "10.22.2.0/24", "10.22.3.0/24"]
  private_subnets  = ["10.22.11.0/24", "10.22.12.0/24", "10.22.13.0/24"]
  database_subnets = ["10.22.21.0/24", "10.22.22.0/24", "10.22.23.0/24"]
  single_nat_gateway = true
  tags             = local.tags
}
```

### vpc-endpoints-network
**Purpose:** VPC endpoints for private subnet access to AWS services (S3, DynamoDB, Secrets Manager, ECR, CloudWatch).
| Key Inputs | Key Outputs |
|------------|-------------|
| `vpc_id`, `private_subnet_ids`, `region` | `endpoint_ids` |

### bastion_host
**Purpose:** EC2 bastion host for secure SSH/SSM access to private resources.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `subnet_id`, `key_name`, `instance_type` | `instance_id`, `public_ip`, `security_group_id` |

### client_VPN_endpoints
**Purpose:** AWS Client VPN for remote access to VPC resources.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `subnet_ids`, `server_cert_arn`, `client_cidr` | `vpn_endpoint_id` |

---

## 2. Load Balancing & CDN

### alb
**Purpose:** Application Load Balancer with security groups, listeners, target groups (supports blue-green).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `subnet_ids`, `certificate_arn` | `alb_arn`, `alb_arn_suffix`, `alb_dns_name` |
| `container_port`, `health_check_path`, `allow_cloudfront_prefix_list` | `target_group_blue_arn`, `target_group_green_arn`, `security_group_id` |
| `load_balancer_type` (validates: "alb" or "nlb") | `listener_arn` |

### nlb
**Purpose:** Network Load Balancer for TCP/UDP workloads.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `subnet_ids`, `container_port` | `nlb_arn`, `nlb_dns_name`, `target_group_arn` |

### cloudfront
**Purpose:** CloudFront distribution with custom origins, OAC, CloudFront functions (SPA routing, basic auth).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `origin_domain`, `acm_certificate_arn` (us-east-1) | `distribution_id`, `distribution_domain_name` |
| `s3_origin_id`, `enable_spa_routing`, `enable_basic_auth` | `distribution_arn` |
| `custom_error_responses`, `price_class` | |

### acm
**Purpose:** ACM certificate with DNS validation via Route53.
| Key Inputs | Key Outputs |
|------------|-------------|
| `domain_name`, `zone_id`, `subject_alternative_names` | `certificate_arn`, `domain_validation_options` |
| `create_certificate` (conditional) | |

### internal_acm
**Purpose:** ACM certificate for internal/private domains.
| Key Inputs | Key Outputs |
|------------|-------------|
| `domain_name`, `zone_id` | `certificate_arn` |

---

## 3. Container & Compute

### ecs_cluster
**Purpose:** ECS cluster setup (Fargate or EC2 capacity providers).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `tags` | `cluster_id`, `cluster_arn`, `cluster_name` |

### ecs
**Purpose:** ECS service with task definition, load balancer integration, and CodeDeploy blue-green support.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `region`, `cluster_name`, `vpc_id`, `subnet_ids` | `service_name`, `task_definition_family`, `task_definition_arn` |
| `container_names`, `container_port`, `repository_url`, `repository_arn`, `bootstrap_image_tag` | `ecs_task_role_arn`, `ecs_task_execution_role_arn` |
| `http_prod_listener_arn`, `http_test_listener_arn`, `load_balancer_type`, `nlb_arn` | `lb_target_group_blue_arn`, `lb_target_group_green_arn` |
| `task_cpu_size`, `task_memory_size`, `desired_task_count`, `cpu_architecture` | `ecs_security_group_id`, `ecs_cloudwatch_log_group_name` |
| `create_app_secret`, `secret_arns` | `app_secrets_arn` |

Key patterns:
- `deployment_controller { type = "CODE_DEPLOY" }` for blue-green
- `lifecycle { ignore_changes = [load_balancer, task_definition] }` when CodeDeploy manages
- Container definitions via `templatefile()` from `.json.tpl` files
- **No environment-variable or secret inputs.** The bootstrap revision is registered with empty
  `environment` and `secrets`; the module creates (optionally) one empty `<app_name>-secrets`
  container and grants the task read access. The wiring belongs to the deploy pipeline: the app
  CI/CD kit renders it from `deploy/ecs/<env>.env` (plain) and `deploy/ecs/<env>.secrets` (keys of
  `app_secrets_arn`) — `knowledge/templates/app-cicd/README.md` → *Runtime config and secrets*

### ecs_server(sample)
**Purpose:** Sample ECS server configuration for reference.

### ecr_private_registry
**Purpose:** ECR repository with lifecycle policies for image retention.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `image_tag_mutability`, `max_image_count` | `repository_url`, `repository_arn` |

---

## 4. Database

### rds
**Purpose:** RDS Aurora cluster (PostgreSQL/MySQL) with optional Global Database, enhanced monitoring, parameter groups.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `database_subnet_ids`, `engine` | `cluster_endpoint`, `reader_endpoint`, `cluster_id` |
| `engine_version`, `instance_class`, `instance_count` | `port`, `security_group_id`, `secret_arn` |
| `master_username`, `database_name` | `cluster_arn` |
| `setup_globaldb`, `setup_as_secondary`, `monitoring_interval` | |
| `allowed_security_groups`, `tags` | |

### rds_secret_rotation
**Purpose:** Automatic RDS password rotation via Secrets Manager and Lambda.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `secret_arn`, `rotation_days` | `rotation_lambda_arn` |
| `rds_cluster_id`, `vpc_id`, `subnet_ids` | |

### rds_rotation_rollout
**Purpose:** Rollout strategy for database credential rotation (triggers ECS redeployment after rotation).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `ecs_cluster`, `ecs_service` | `lambda_arn` |
| `secret_arn`, `code_deploy_bucket` | |

---

## 5. Caching

### elasticache_server_based
**Purpose:** ElastiCache cluster (Redis or Memcached) with server-based instances.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `subnet_ids`, `engine` | `endpoint`, `port`, `security_group_id` |
| `node_type`, `num_cache_nodes` | |

### elasticache_serverless
**Purpose:** ElastiCache Serverless with Valkey engine, auto-scaling, daily snapshots.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `vpc_id`, `subnet_ids` | `endpoint`, `security_group_id` |
| `snapshot_retention_limit` | |

### cloudwatch_alarm_elasticache_server_based
**Purpose:** CloudWatch alarms for ElastiCache metrics (CPU, memory, evictions).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `cluster_id`, `alarm_actions` | `alarm_arns` |

---

## 6. Security & IAM

### iam_role
**Purpose:** Reusable service-principal IAM role with managed-policy attachments and optional inline policies.
| Key Inputs | Key Outputs |
|------------|-------------|
| `name`, `identifier` (service principal), `policy_arns_map` | `iam_role_arn`, `iam_role_name` |
| `description`, `inline_policies` (`{ name = { policy = <JSON> } }`), `tags` | |

```hcl
module "ecs_task_role" {
  source          = "../../modules/iam_role"
  name            = "${local.app_name}-ecs-task-role"
  identifier      = "ecs-tasks.amazonaws.com"
  policy_arns_map = { s3 = aws_iam_policy.s3_access.arn }
  inline_policies = { "read-config" = { policy = data.aws_iam_policy_document.read_config.json } }
  tags            = local.tags
}
```

### aws_oidc_with_github_actions
**Purpose:** GitHub Actions OIDC provider + an IAM role trusted by exact workflow claims. Fail-closed.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `github_org`, `github_repositories`, `subject_claims` (required), `create_oidc_provider` | `iam_role_arn`, `iam_role_name`, `oidc_provider_arn` |
| `iam_role_name`, `attach_default_permissions_policy` (default false), `passrole_target_role_arns` | `iam_policy_arn` |

`subject_claims` has no default, is matched with `StringEquals`, rejects `*`/`?`, and each claim must
name a repo in `github_repositories` — one role per environment with
`subject_claims = ["<sub prefix>:environment:<env>"]`. The prefix is `repo:<org>/<repo>`, or
`repo:<org>@<org-id>/<repo>@<repo-id>` for a repo created, renamed or transferred after 2026-07-15
(`github_org` / `github_repositories` stay plain names either way). The role has **no permissions** unless the
caller attaches the target's least-privilege policy to `iam_role_name` (`/iac-implement` Phase 3,
*Deploy roles for application repos*). `attach_default_permissions_policy = true` is lab only:
ECR/ECS/CodeDeploy/CloudFront/S3 on `Resource: "*"`.
One OIDC provider per account: `create_oidc_provider = false` on every role after the first.

### waf_standard
**Purpose:** WAFv2 with service-type presets (CloudFront, ALB, API Gateway, AppSync, Cognito, App Runner).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `service_type`, `resource_arn` | `web_acl_arn`, `web_acl_id` |
| `rate_limit_override`, `tags` | |

Service presets configure rate limits and managed rule groups automatically based on `service_type`.

### waf_monitoring
**Purpose:** WAF metrics, dashboards, and alerting.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `web_acl_name`, `alarm_actions` | `alarm_arns` |

---

## 7. Storage

### s3_frontend
**Purpose:** S3 bucket for frontend hosting with CloudFront OAC integration and optional CloudFront functions.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `domains`, `acm_certificate_arn`, `route_53_zone_id` | `bucket_name`, `bucket_id`, `bucket_arn` |
| `routing_mode` (`spa` / `nextjs` / `none`), `spa_mode` (set `false` with a router — default `true` answers a missing asset with index.html + 200) | `cloudfront_distribution_id`, `cloudfront_distribution_arn`, `cloudfront_domain_name` |
| `create_cloudfront_function` + `basic_auth_password`, `canonical_domain` (nextjs only), `price_class` | `website_urls`, `basic_auth_secret_arn` |

### s3_backend_storage
**Purpose:** S3 bucket for backend application storage (uploads, attachments, etc.).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `tags` | `bucket_id`, `bucket_arn` |

### s3_api_assets
**Purpose:** S3 bucket for API static assets.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `tags` | `bucket_id`, `bucket_arn` |

---

## 8. Messaging & Notifications

### ses
**Purpose:** AWS SES for email sending with SMTP user and domain identity.
| Key Inputs | Key Outputs |
|------------|-------------|
| `domain`, `email_identities` | `smtp_username`, `smtp_password` |
| `zone_id` | `domain_identity_arn` |

### alert_email
**Purpose:** SNS topic for email-based alerts.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `email_addresses` | `topic_arn` |

### chatbot_slack
**Purpose:** AWS Chatbot integration for Slack notifications.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `slack_channel_id`, `slack_workspace_id` | `chatbot_arn` |
| `sns_topic_arns` | |

---

## 9. Monitoring

### cloudwatch_alarm_ecs
**Purpose:** CloudWatch alarms for ECS service (CPU, memory, error patterns in logs).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `cluster_name`, `service_name` | `alarm_arns` |
| `log_group_name`, `alarm_actions` | |

Monitors: CPU utilization, memory utilization, log pattern matching (ERROR, CRITICAL, Exception).

### cloudwatch_alarm_rds_instance
**Purpose:** CloudWatch alarms for RDS (CPU, connections, storage, replication lag).
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `db_cluster_identifier`, `alarm_actions` | `alarm_arns` |

---

## 10. Deployment

### codedeploy
**Purpose:** AWS CodeDeploy application and deployment group for ECS blue-green deployments.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `ecs_cluster_name`, `ecs_service_name` | `s3_bucket_name` |
| `lb_listener_prod_arn`, `lb_listener_test_arn`, `lb_target_group_blue_name`, `lb_target_group_green_name` | `create_deployment_script` |
| `task_definition_arn`, `container_name`, `container_port`, `deployment_config_name` | (app = `app_name`, group = `<app_name>-dg` — no outputs) |
| `alarm_names` (≤ 10, rollback on ALARM), `termination_wait_time_in_minutes` (default 1), `appspec_retention_days` (default null = never expire the live keys) | |

---

## 11. Scheduled Tasks

Reference environment: `environments/scheduled_ecs_task_sample` (EventBridge → Fargate batch job,
release by pinned image, deploy role with ECR push only).

### ecs_scheduled_task
**Purpose:** ECS cluster, Fargate task definition, log group, execution and task roles for a scheduled job.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `ecr_image_uri` (`<repo>@sha256:…` or `<repo>:<tag>`; `:latest` and untagged rejected), `cluster_name` | `cluster_arn`, `cluster_name`, `task_definition_arn`, `task_definition_family` |
| `task_cpu`, `task_memory`, `container_environment`, `container_secrets`, `task_role_policy_arns`, `task_execution_role_policy_arns` | `task_role_arn`, `task_execution_role_arn`, `log_group_name` |

### scheduled_task_eventbridge
**Purpose:** EventBridge schedule rule and its role, starting an ECS task or a Lambda.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `schedule_expression`, `target_type` (`ecs`/`lambda`), `enable_rule` | `rule_name`, `rule_arn`, `eventbridge_role_arn` |
| `ecs_cluster_arn`, `ecs_task_definition_arn`, `ecs_pass_role_arns` (task + execution role; empty = any role to ecs-tasks), `ecs_subnet_ids`, `ecs_security_group_ids` | |

The role may `ecs:RunTask` that task definition in that cluster only.

### cloudwatch_alarm_ecs_scheduled_task
**Purpose:** Scheduled-task alarms — error lines in the log (metric filters), CPU and memory.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `cluster_name`, `log_group_name`, `chatbot_alert_sns_topic_arn` | `task_failed_alarm_arn`, `log_errors_alarm_arn` |
| `task_failure_log_pattern`, `log_error_pattern`, `cpu_high_threshold`, `memory_high_threshold` | `cpu_high_alarm_arn`, `memory_high_alarm_arn` |

### cloudwatch_alarm_eventbridge
**Purpose:** Rule alarms — failed invocations, throttling, heartbeat (the rule stopped firing), optional DLQ.
| Key Inputs | Key Outputs |
|------------|-------------|
| `app_name`, `rule_name`, `chatbot_alert_sns_topic_arn` | `failed_invocations_alarm_arn`, `invocations_low_alarm_arn` |
| `enable_invocations_monitoring`, `invocations_low_period`, `enable_dlq_monitoring`, `dlq_name` | `throttled_rules_alarm_arn`, `dlq_messages_alarm_arn` |

---

## Common Module Composition Pattern

```hcl
# environments/tokyo-staging/main.tf

module "network"    { source = "../../modules/network" ... }
module "alb"        { source = "../../modules/alb"
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.public_subnet_ids
  ...
}
module "ecs_cluster" { source = "../../modules/ecs_cluster" ... }
module "ecs"         { source = "../../modules/ecs"
  cluster_id           = module.ecs_cluster.cluster_id
  vpc_id               = module.network.vpc_id
  subnet_ids           = module.network.private_subnet_ids
  target_group_blue_arn  = module.alb.target_group_blue_arn
  target_group_green_arn = module.alb.target_group_green_arn
  ...
}
module "rds"         { source = "../../modules/rds"
  vpc_id              = module.network.vpc_id
  database_subnet_ids = module.network.database_subnet_ids
  allowed_security_groups = { ecs = module.ecs.security_group_id }
  ...
}
module "codedeploy"  { source = "../../modules/codedeploy"
  ecs_cluster_name         = module.ecs_cluster.cluster_name
  ecs_service_name         = module.ecs.service_name
  listener_arn             = module.alb.listener_arn
  target_group_blue_name   = module.alb.target_group_blue_name
  target_group_green_name  = module.alb.target_group_green_name
  ...
}
```
