locals {
  app_namespace = var.prefix
  private_zone  = "${var.prefix}.internal"
}

module "network" {
  source                = "./modules/network"
  prefix                = var.prefix
  vpc_cidr              = var.vpc_cidr
  azs                   = var.azs
  backup_retention_days = var.backup_retention_days
}

module "security" {
  source   = "./modules/security"
  prefix   = var.prefix
  vpc_id   = module.network.vpc_id
  vpc_cidr = var.vpc_cidr
}

module "storage" {
  source                = "./modules/storage"
  prefix                = var.prefix
  backup_retention_days = var.backup_retention_days
}

# SNS lives at the root so both IAM (Alertmanager publish) and the alarms can use it.
# Not encrypted with the AWS-managed aws/sns key on purpose: CloudWatch alarms
# and AWS Budgets cannot publish to topics using that key (a CMK costs $1/month).
resource "aws_sns_topic" "alerts" {
  name = "${var.prefix}-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "aws_caller_identity" "me" {}

data "aws_iam_policy_document" "sns" {
  statement {
    sid       = "AwsServicesPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com", "cloudwatch.amazonaws.com"]
    }
  }
  statement {
    sid       = "AccountPublish"
    actions   = ["sns:Publish", "sns:Subscribe", "sns:GetTopicAttributes"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.me.account_id}:root"]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.sns.json
}

module "iam" {
  source                      = "./modules/iam"
  prefix                      = var.prefix
  bucket_arns                 = module.storage.bucket_arns
  ecr_repository_arn          = module.storage.ecr_repository_arn
  alerts_topic_arn            = aws_sns_topic.alerts.arn
  github_repo                 = var.github_repo
  github_repo_with_ids        = var.github_repo_with_ids
  create_github_oidc_provider = var.create_github_oidc_provider
}

module "edge" {
  source            = "./modules/edge"
  prefix            = var.prefix
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids
  alb_sg_id         = module.security.alb_sg_id
  domain_name       = var.domain_name
  route53_zone_id   = var.route53_zone_id
}

module "database" {
  source                  = "./modules/database"
  prefix                  = var.prefix
  region                  = var.region
  azs                     = var.azs
  data_subnet_ids         = module.network.data_subnet_ids
  data_cidrs              = module.network.data_cidrs
  app_cidrs               = module.network.app_cidrs
  db_sg_id                = module.security.db_sg_id
  instance_profile        = module.iam.instance_profiles["db"]
  backups_bucket          = module.storage.bucket_names["backups"]
  backup_retention_days   = var.backup_retention_days
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  depends_on              = [module.network] # NAT must exist for package installs
}

module "clickhouse" {
  source                = "./modules/clickhouse"
  prefix                = var.prefix
  region                = var.region
  az                    = var.azs[1]
  subnet_id             = module.network.data_subnet_ids[1]
  subnet_cidr           = module.network.data_cidrs[1]
  app_cidrs             = module.network.app_cidrs
  ch_sg_id              = module.security.ch_sg_id
  instance_profile      = module.iam.instance_profiles["clickhouse"]
  backups_bucket        = module.storage.bucket_names["backups"]
  backup_retention_days = var.backup_retention_days
  password_min_length   = var.password_min_length
  depends_on            = [module.network]
}

module "k3s" {
  source           = "./modules/k3s"
  prefix           = var.prefix
  region           = var.region
  vpc_cidr         = var.vpc_cidr
  app_subnet_ids   = module.network.app_subnet_ids
  app_cidrs        = module.network.app_cidrs
  node_sg_id       = module.security.node_sg_id
  server_profile   = module.iam.instance_profiles["k3s-server"]
  agent_profile    = module.iam.instance_profiles["k3s-agent"]
  target_group_arn = module.edge.target_group_arn
  backups_bucket   = module.storage.bucket_names["backups"]
  ecr_registry     = split("/", module.storage.ecr_repository_url)[0]
  app_namespace    = local.app_namespace
  private_zone     = local.private_zone
  node_cpu_target  = var.hpa_cpu_target
  agent_min        = var.agent_min
  agent_max        = var.agent_max
  depends_on       = [module.network]
}

module "monitoring" {
  source                = "./modules/monitoring"
  prefix                = var.prefix
  region                = var.region
  alert_email           = var.alert_email
  alert_cpu_pct         = var.alert_cpu_pct
  alert_5xx_per_min     = var.alert_5xx_per_min
  monthly_budget_usd    = var.monthly_budget_usd
  backup_retention_days = var.backup_retention_days
  alb_arn_suffix        = module.edge.alb_arn_suffix
  tg_arn_suffix         = module.edge.target_group_arn_suffix
  agents_asg_name       = module.k3s.agents_asg_name
  dlm_role_arn          = module.iam.dlm_role_arn
  alerts_topic_arn      = aws_sns_topic.alerts.arn
  vm_instance_ids = {
    k3s-server = module.k3s.server_instance_id
    pg-a       = module.database.instance_ids["pg_a"]
    pg-b       = module.database.instance_ids["pg_b"]
    clickhouse = module.clickhouse.instance_id
  }
}
