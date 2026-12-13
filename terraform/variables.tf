# ======================================================================
#  Personal variant (CSS4005 final project) - every value used below.
# ======================================================================
variable "prefix" {
  description = "variant resource_prefix: every resource name and tag starts with it"
  type        = string
  default     = "ci-angelina-ivleva-0834"
}

variable "vpc_cidr" {
  description = "variant vpc_cidr"
  type        = string
  default     = "10.170.0.0/16"
}

variable "hpa_cpu_target" {
  description = "variant hpa_cpu_target (%), also the node ASG target-tracking value (traffic_pattern = spiky)"
  type        = number
  default     = 50
}

variable "password_min_length" {
  description = "variant password_min_length (PostgreSQL credcheck, ClickHouse password_complexity, app checker, CI test)"
  type        = number
  default     = 15
}

variable "password_require_symbol" {
  description = "variant password_require_symbol"
  type        = bool
  default     = true
}

variable "alert_cpu_pct" {
  description = "variant alert_cpu_pct: CPU alarm threshold"
  type        = number
  default     = 60
}

variable "alert_5xx_per_min" {
  description = "variant alert_5xx_per_min: 5xx alarm threshold"
  type        = number
  default     = 20
}

variable "backup_retention_days" {
  description = "variant backup_retention_days: pgBackRest, S3 lifecycle, EBS snapshots, etcd snapshots"
  type        = number
  default     = 14
}

variable "monthly_budget_usd" {
  description = "variant monthly_budget_usd: AWS Budget cap"
  type        = number
  default     = 40
}

# ======================================================================
#  Deployment settings
# ======================================================================
variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "azs" {
  type    = list(string)
  default = ["eu-central-1a", "eu-central-1b"]
}

variable "owner" {
  type    = string
  default = "Angelina Ivleva"
}

variable "alert_email" {
  description = "E-mail for alarms and budget notifications (confirm the SNS subscription mail)."
  type        = string
  default     = ""
}

variable "github_repo" {
  type    = string
  default = "angelinaivleva/cloud-final"
}

variable "github_repo_with_ids" {
  description = "Same repo as owner@owner_id/repo@repo_id (GitHub OIDC subject with immutable ids)"
  type        = string
  default     = "angelinaivleva@239139820/cloud-final@1494787248"
}

variable "create_github_oidc_provider" {
  description = "false if the account already has the token.actions.githubusercontent.com provider"
  type        = bool
  default     = true
}

variable "domain_name" {
  description = "Optional public hostname (needs route53_zone_id). Empty = self-signed cert on the ALB DNS name."
  type        = string
  default     = ""
}

variable "route53_zone_id" {
  type    = string
  default = ""
}

variable "agent_min" {
  type    = number
  default = 2
}

variable "agent_max" {
  type    = number
  default = 4
}
