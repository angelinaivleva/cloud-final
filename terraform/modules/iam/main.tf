# Least-privilege identities. Every EC2 role gets only:
#   - SSM Session Manager (instead of SSH),
#   - read access to ITS OWN SecureString parameters under /<prefix>/...,
#   - the S3 prefixes it writes backups to.
variable "prefix" { type = string }
variable "bucket_arns" { type = map(string) }
variable "ecr_repository_arn" { type = string }
variable "alerts_topic_arn" { type = string }
variable "github_repo_with_ids" {
  description = "owner@owner_id/repo@repo_id: the OIDC subject format GitHub uses for newer repositories"
  type        = string
}
variable "github_repo" {
  type        = string
  description = "owner/name of the GitHub repository allowed to assume the CI role"
}
variable "create_github_oidc_provider" {
  type    = bool
  default = true
}

data "aws_caller_identity" "me" {}
data "aws_region" "current" {}

locals {
  ssm_arn = "arn:aws:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.me.account_id}:parameter/${var.prefix}"
  ec2_trust = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

# ------------------------------------------------------------------ roles
resource "aws_iam_role" "ec2" {
  for_each           = toset(["k3s-server", "k3s-agent", "db", "clickhouse"])
  name               = "${var.prefix}-${each.key}-role"
  assume_role_policy = local.ec2_trust
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  for_each   = aws_iam_role.ec2
  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2" {
  for_each = aws_iam_role.ec2
  name     = "${var.prefix}-${each.key}-profile"
  role     = each.value.name
}

# ---- k3s nodes (server + agents). Pods inherit this via IMDS (hop limit 2):
# External Secrets reads parameters, the app reads/writes attachments.
data "aws_iam_policy_document" "node" {
  statement {
    sid     = "ReadAppSecrets"
    actions = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = [
      "${local.ssm_arn}/app/*",
      "${local.ssm_arn}/k3s/token",
      "${local.ssm_arn}/grafana/*",
      "${local.ssm_arn}/db/app_rw_password",
      "${local.ssm_arn}/clickhouse/analytics_password",
    ]
  }
  statement {
    sid       = "Attachments"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${var.bucket_arns["attachments"]}/items/*"]
  }
  statement {
    sid       = "AttachmentsBucketCheck"
    actions   = ["s3:ListBucket"]
    resources = [var.bucket_arns["attachments"]]
  }
  statement {
    sid       = "ExternalSecretsStoreValidation"
    actions   = ["ssm:DescribeParameters"]
    resources = ["*"] # metadata only; values still need GetParameter on the paths above
  }
  statement {
    sid       = "AlertmanagerToSns"
    actions   = ["sns:Publish"]
    resources = [var.alerts_topic_arn]
  }
}

resource "aws_iam_role_policy" "node_server" {
  name   = "node"
  role   = aws_iam_role.ec2["k3s-server"].id
  policy = data.aws_iam_policy_document.node.json
}

resource "aws_iam_role_policy" "node_agent" {
  name   = "node"
  role   = aws_iam_role.ec2["k3s-agent"].id
  policy = data.aws_iam_policy_document.node.json
}

# Server only: etcd snapshots, pulling deploy manifests, refreshing the ECR pull secret.
data "aws_iam_policy_document" "server_extra" {
  statement {
    sid       = "EtcdSnapshots"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.bucket_arns["backups"]}/etcd/*"]
  }
  statement {
    sid       = "ListBackupsAndArtifacts"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [var.bucket_arns["backups"], var.bucket_arns["artifacts"]]
  }
  statement {
    sid       = "ReadDeployManifests"
    actions   = ["s3:GetObject"]
    resources = ["${var.bucket_arns["artifacts"]}/deploy/*"]
  }
  statement {
    sid       = "EcrToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this action does not support resource-level permissions
  }
  statement {
    sid       = "EcrPull"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [var.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "server_extra" {
  name   = "server-extra"
  role   = aws_iam_role.ec2["k3s-server"].id
  policy = data.aws_iam_policy_document.server_extra.json
}

# ---- PostgreSQL VMs
data "aws_iam_policy_document" "db" {
  statement {
    sid       = "DbSecrets"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["${local.ssm_arn}/db/*", "${local.ssm_arn}/pgbackrest/*"]
  }
  statement {
    sid       = "PgBackRestRepo"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.bucket_arns["backups"]}/pgbackrest/*"]
  }
  statement {
    sid       = "PgBackRestList"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [var.bucket_arns["backups"]]
  }
}

resource "aws_iam_role_policy" "db" {
  name   = "db"
  role   = aws_iam_role.ec2["db"].id
  policy = data.aws_iam_policy_document.db.json
}

# ---- ClickHouse VM
data "aws_iam_policy_document" "clickhouse" {
  statement {
    sid       = "ChSecrets"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["${local.ssm_arn}/clickhouse/*"]
  }
  statement {
    sid       = "ChBackups"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]
    resources = ["${var.bucket_arns["backups"]}/clickhouse/*"]
  }
  statement {
    sid       = "ChList"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [var.bucket_arns["backups"]]
  }
}

resource "aws_iam_role_policy" "clickhouse" {
  name   = "clickhouse"
  role   = aws_iam_role.ec2["clickhouse"].id
  policy = data.aws_iam_policy_document.clickhouse.json
}

# ------------------------------------------------------------------ DLM (EBS snapshots)
resource "aws_iam_role" "dlm" {
  name = "${var.prefix}-dlm-role"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "dlm.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

# ------------------------------------------------------------------ GitHub Actions (OIDC, no stored keys)
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

resource "aws_iam_role" "github" {
  name = "${var.prefix}-github-deploy"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = local.oidc_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike = {
          # only the main branch and the protected "production" environment.
          # GitHub sends either the classic subject (owner/repo) or, for newer
          # repositories, one with immutable ids (owner@id/repo@id): accept both.
          "token.actions.githubusercontent.com:sub" = [
            "repo:${var.github_repo}:ref:refs/heads/main",
            "repo:${var.github_repo}:environment:production",
            "repo:${var.github_repo_with_ids}:ref:refs/heads/main",
            "repo:${var.github_repo_with_ids}:environment:production",
          ]
        }
      }
    }]
  })
}

data "aws_iam_policy_document" "github" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "EcrPushPull"
    actions = [
      "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage",
      "ecr:DescribeImages", "ecr:DescribeImageScanFindings",
    ]
    resources = [var.ecr_repository_arn]
  }
  statement {
    sid       = "UploadManifests"
    actions   = ["s3:PutObject"]
    resources = ["${var.bucket_arns["artifacts"]}/deploy/*"]
  }
  statement {
    sid       = "RunDeployOnServerOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${data.aws_region.current.region}:${data.aws_caller_identity.me.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Role"
      values   = ["k3s-server"]
    }
  }
  statement {
    sid       = "RunShellDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${data.aws_region.current.region}::document/AWS-RunShellScript"]
  }
  statement {
    sid       = "ReadCommandResult"
    actions   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations", "ec2:DescribeInstances"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "github" {
  name   = "deploy"
  role   = aws_iam_role.github.id
  policy = data.aws_iam_policy_document.github.json
}

output "instance_profiles" { value = { for k, p in aws_iam_instance_profile.ec2 : k => p.name } }
output "role_arns" { value = { for k, r in aws_iam_role.ec2 : k => r.arn } }
output "dlm_role_arn" { value = aws_iam_role.dlm.arn }
output "github_role_arn" { value = aws_iam_role.github.arn }
