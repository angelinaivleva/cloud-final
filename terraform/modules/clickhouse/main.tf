# Self-hosted ClickHouse (analytics side-store) in the data tier, AZ b.
variable "prefix" { type = string }
variable "region" { type = string }
variable "az" { type = string }
variable "subnet_id" { type = string }
variable "subnet_cidr" { type = string }
variable "app_cidrs" { type = list(string) }
variable "ch_sg_id" { type = string }
variable "instance_profile" { type = string }
variable "backups_bucket" { type = string }
variable "backup_retention_days" { type = number }
variable "password_min_length" { type = number }
variable "instance_type" {
  type    = string
  default = "t4g.small"
}

data "aws_ssm_parameter" "ubuntu_arm" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id"
}

resource "aws_ebs_volume" "data" {
  availability_zone = var.az
  size              = 10
  type              = "gp3"
  encrypted         = true
  tags              = { Name = "${var.prefix}-clickhouse-data", Snapshot = "${var.prefix}-db" }
}

resource "aws_launch_template" "ch" {
  name_prefix   = "${var.prefix}-clickhouse-"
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
    subnet_id                   = var.subnet_id
    private_ip_address          = cidrhost(var.subnet_cidr, 20)
    security_groups             = [var.ch_sg_id]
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
  user_data = base64encode(templatefile("${path.module}/../../templates/clickhouse.sh.tftpl", {
    prefix                = var.prefix
    region                = var.region
    hardening             = file("${path.module}/../../templates/hardening.sh")
    data_volume_id        = aws_ebs_volume.data.id
    backups_bucket        = var.backups_bucket
    backup_retention_days = var.backup_retention_days
    password_min_length   = var.password_min_length
    app_cidrs             = var.app_cidrs
  }))
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-clickhouse", Role = "clickhouse" }
  }
}

resource "aws_instance" "ch" {
  launch_template {
    id      = aws_launch_template.ch.id
    version = aws_launch_template.ch.latest_version
  }
  tags = { Name = "${var.prefix}-clickhouse", Role = "clickhouse" }
  lifecycle {
    ignore_changes = [launch_template]
  }
}

resource "aws_volume_attachment" "data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.ch.id
}

output "instance_id" { value = aws_instance.ch.id }
output "private_ip" { value = aws_instance.ch.private_ip }
