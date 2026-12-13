data "aws_ssm_parameter" "ubuntu_arm" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id"
}

locals {
  server_ip  = cidrhost(var.app_cidrs[0], 10) # 10.170.10.10
  server_url = "https://${local.server_ip}:6443"
  common = {
    prefix            = var.prefix
    region            = var.region
    k3s_channel       = var.k3s_channel
    server_ip         = local.server_ip
    server_url        = local.server_url
    vpc_cidr          = var.vpc_cidr
    traefik_node_port = var.traefik_node_port
    backups_bucket    = var.backups_bucket
    ecr_registry      = var.ecr_registry
    app_namespace     = var.app_namespace
    private_zone      = var.private_zone
  }
  hardening = file("${path.module}/../../templates/hardening.sh")
}

# ------------------------------------------------------------------ server
resource "aws_launch_template" "server" {
  name_prefix   = "${var.prefix}-k3s-server-"
  ebs_optimized = true
  image_id      = data.aws_ssm_parameter.ubuntu_arm.value
  instance_type = var.server_instance_type
  # no key_name: there is no SSH key at all, access is SSM Session Manager
  iam_instance_profile {
    name = var.server_profile
  }
  # Network config lives entirely in the template (one ENI with the fixed IP and
  # the SG). EC2 rejects template-level SGs combined with instance-level network
  # settings ("Network interfaces and an instance-level security groups ...").
  network_interfaces {
    device_index                = 0
    subnet_id                   = var.app_subnet_ids[0]
    private_ip_address          = local.server_ip
    security_groups             = [var.node_sg_id]
    associate_public_ip_address = false
    delete_on_termination       = true
  }
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # pods (External Secrets) use the node role
  }
  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
  user_data = base64encode(templatefile("${path.module}/../../templates/k3s-server.sh.tftpl", merge(local.common, { hardening = local.hardening })))
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-server", Role = "k3s-server" }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-k3s-server-root" }
  }
}

resource "aws_instance" "server" {
  launch_template {
    id      = aws_launch_template.server.id
    version = aws_launch_template.server.latest_version
  }
  tags = { Name = "${var.prefix}-k3s-server", Role = "k3s-server" }
  lifecycle {
    ignore_changes = [launch_template] # replacing the control plane is a deliberate action
  }
}

resource "aws_lb_target_group_attachment" "server" {
  target_group_arn = var.target_group_arn
  target_id        = aws_instance.server.id
  port             = var.traefik_node_port
}

# ------------------------------------------------------------------ agents (autoscaled, 2 AZs)
resource "aws_launch_template" "agent" {
  name_prefix   = "${var.prefix}-k3s-agent-"
  ebs_optimized = true
  image_id      = data.aws_ssm_parameter.ubuntu_arm.value
  iam_instance_profile {
    name = var.agent_profile
  }
  vpc_security_group_ids = [var.node_sg_id]
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }
  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
  user_data = base64encode(templatefile("${path.module}/../../templates/k3s-agent.sh.tftpl", merge(local.common, { hardening = local.hardening })))
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-agent", Role = "k3s-agent" }
  }
  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.prefix}-k3s-agent-root" }
  }
}

resource "aws_autoscaling_group" "agents" {
  name                = "${var.prefix}-k3s-agents"
  vpc_zone_identifier = var.app_subnet_ids
  min_size            = var.agent_min
  max_size            = var.agent_max
  desired_capacity    = var.agent_min
  # EC2 (not ELB): /readyz fails on every node until the app is deployed or
  # while the DB is down, and ELB health would make the ASG replace healthy nodes.
  health_check_type         = "EC2"
  health_check_grace_period = 300
  target_group_arns         = [var.target_group_arn]
  capacity_rebalance        = true
  default_instance_warmup   = 180
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupMinSize", "GroupMaxSize"]

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = 1 # one stable node, the rest spot
      on_demand_percentage_above_base_capacity = 0
      spot_allocation_strategy                 = "price-capacity-optimized"
    }
    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.agent.id
        version            = "$Latest"
      }
      dynamic "override" {
        for_each = var.agent_instance_types
        content {
          instance_type = override.value
        }
      }
    }
  }

  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.prefix}-k3s-agent"
    propagate_at_launch = true
  }
  tag {
    key                 = "Role"
    value               = "k3s-agent"
    propagate_at_launch = true
  }

  lifecycle {
    ignore_changes = [desired_capacity]
  }
  depends_on = [aws_instance.server]
}

# Spiky traffic -> target tracking (reacts in ~1-3 min, scales in slowly).
resource "aws_autoscaling_policy" "cpu_target" {
  name                      = "${var.prefix}-agents-cpu-target"
  autoscaling_group_name    = aws_autoscaling_group.agents.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 180
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.node_cpu_target
  }
}

output "server_instance_id" { value = aws_instance.server.id }
output "server_private_ip" { value = aws_instance.server.private_ip }
output "agents_asg_name" { value = aws_autoscaling_group.agents.name }
