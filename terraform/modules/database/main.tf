# Self-hosted PostgreSQL: primary in AZ a, streaming replica in AZ b, each on
# its own VM in the private data tier with a separate encrypted data volume.
variable "prefix" { type = string }
variable "region" { type = string }
variable "azs" { type = list(string) }
variable "data_subnet_ids" { type = list(string) }
variable "data_cidrs" { type = list(string) }
variable "app_cidrs" { type = list(string) }
variable "db_sg_id" { type = string }
variable "instance_profile" { type = string }
variable "backups_bucket" { type = string }
variable "backup_retention_days" { type = number }
variable "password_min_length" { type = number }
variable "password_require_symbol" { type = bool }
variable "pg_version" {
  type    = string
  default = "18"
}
variable "instance_type" {
  type    = string
  default = "t4g.micro"
}
variable "data_volume_gb" {
  type    = number
  default = 10
}

data "aws_ssm_parameter" "ubuntu_arm" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id"
}

locals {
  nodes = {
    pg_a = { idx = 0, initial_role = "primary", peer = "pg_b" }
    pg_b = { idx = 1, initial_role = "replica", peer = "pg_a" }
  }
  ips        = { for k, n in local.nodes : k => cidrhost(var.data_cidrs[n.idx], 10) }
  primary_ip = local.ips["pg_a"]
}

resource "aws_ebs_volume" "data" {
  for_each          = local.nodes
  availability_zone = var.azs[each.value.idx]
  size              = var.data_volume_gb
  type              = "gp3"
  encrypted         = true
  tags = {
    Name     = "${var.prefix}-${replace(each.key, "_", "-")}-data"
    Snapshot = "${var.prefix}-db" # selected by the DLM policy below
  }
}

resource "aws_launch_template" "pg" {
  for_each      = local.nodes
  name_prefix   = "${var.prefix}-${replace(each.key, "_", "-")}-"
  ebs_optimized = true
  image_id      = data.aws_ssm_parameter.ubuntu_arm.value
  instance_type = var.instance_type
  iam_instance_profile {
    name = var.instance_profile
  }
  # Network config lives entirely in the template (one ENI with the fixed IP and
  # the SG). EC2 rejects template-level SGs combined with instance-level network
  # settings ("Network interfaces and an instance-level security groups ...").
  network_interfaces {
    device_index                = 0
    subnet_id                   = var.data_subnet_ids[each.value.idx]
    private_ip_address          = local.ips[each.key]
    security_groups             = [var.db_sg_id]
    associate_public_ip_address = false
    delete_on_termination       = true
  }
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 8
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
  user_data = base64encode(templatefile("${path.module}/../../templates/postgres.sh.tftpl", {
    prefix                = var.prefix
    region                = var.region
    hardening             = file("${path.module}/../../templates/hardening.sh")
    pg_version            = var.pg_version
    node_name             = each.key
    peer_slot             = each.value.peer
    initial_role          = each.value.initial_role
    primary_ip            = local.primary_ip
    data_volume_id        = aws_ebs_volume.data[each.key].id
    backups_bucket        = var.backups_bucket
    backup_retention_days = var.backup_retention_days
    password_min_length   = var.password_min_length
    password_min_special  = var.password_require_symbol ? 1 : 0
    app_cidrs             = var.app_cidrs
    data_cidrs            = var.data_cidrs
  }))
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-${replace(each.key, "_", "-")}", Role = "postgres", Node = each.key }
  }
}

resource "aws_instance" "pg" {
  for_each = local.nodes
  launch_template {
    id      = aws_launch_template.pg[each.key].id
    version = aws_launch_template.pg[each.key].latest_version
  }
  tags = { Name = "${var.prefix}-${replace(each.key, "_", "-")}", Role = "postgres", Node = each.key }
  lifecycle {
    ignore_changes = [launch_template]
  }
}

resource "aws_volume_attachment" "data" {
  for_each    = local.nodes
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[each.key].id
  instance_id = aws_instance.pg[each.key].id
}

output "instance_ids" { value = { for k, i in aws_instance.pg : k => i.id } }
output "private_ips" { value = local.ips }
output "primary_ip" { value = local.primary_ip }
output "data_volume_ids" { value = { for k, v in aws_ebs_volume.data : k => v.id } }
