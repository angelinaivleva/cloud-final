# CloudWatch alarms (variant thresholds), SNS, budget, EBS snapshot policy, dashboard.
variable "prefix" { type = string }
variable "region" { type = string }
variable "alert_email" { type = string }
variable "alert_cpu_pct" { type = number }
variable "alert_5xx_per_min" { type = number }
variable "monthly_budget_usd" { type = number }
variable "backup_retention_days" { type = number }
variable "alb_arn_suffix" { type = string }
variable "tg_arn_suffix" { type = string }
variable "agents_asg_name" { type = string }
variable "vm_instance_ids" {
  type        = map(string)
  description = "Stateful single VMs: k3s server, PostgreSQL nodes, ClickHouse."
}
variable "dlm_role_arn" { type = string }
variable "alerts_topic_arn" { type = string }

# ---------- CPU > alert_cpu_pct (60 %) ----------
resource "aws_cloudwatch_metric_alarm" "vm_cpu" {
  for_each            = var.vm_instance_ids
  alarm_name          = "${var.prefix}-${each.key}-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "CPU of ${each.key} above ${var.alert_cpu_pct}% for 5 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = each.value }
  statistic           = "Average"
  period              = 300 # basic (free) EC2 monitoring granularity
  evaluation_periods  = 1
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = [var.alerts_topic_arn]
  ok_actions          = [var.alerts_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "asg_cpu" {
  alarm_name          = "${var.prefix}-agents-cpu-above-${var.alert_cpu_pct}"
  alarm_description   = "Average CPU of the k3s agent ASG above ${var.alert_cpu_pct}% for 5 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = var.agents_asg_name }
  statistic           = "Average"
  period              = 300 # basic (free) EC2 monitoring granularity
  evaluation_periods  = 1
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [var.alerts_topic_arn]
  ok_actions          = [var.alerts_topic_arn]
}

# ---------- 5xx > alert_5xx_per_min (20) per minute ----------
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "${var.prefix}-5xx-above-${var.alert_5xx_per_min}-per-min"
  alarm_description   = "More than ${var.alert_5xx_per_min} HTTP 5xx per minute (target + ALB generated)"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alerts_topic_arn]
  ok_actions          = [var.alerts_topic_arn]

  metric_query {
    id          = "total"
    expression  = "FILL(t5xx,0) + FILL(e5xx,0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "t5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      period      = 60
      stat        = "Sum"
    }
  }
  metric_query {
    id = "e5xx"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = { LoadBalancer = var.alb_arn_suffix }
      period      = 60
      stat        = "Sum"
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_targets" {
  alarm_name          = "${var.prefix}-unhealthy-targets"
  alarm_description   = "At least one k3s node fails the /readyz health check"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.tg_arn_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [var.alerts_topic_arn]
  ok_actions          = [var.alerts_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "p95_latency" {
  alarm_name          = "${var.prefix}-p95-latency-above-1s"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = { LoadBalancer = var.alb_arn_suffix }
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 5
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.alerts_topic_arn]
  ok_actions          = [var.alerts_topic_arn]
}

# ---------- self-healing for the single stateful VMs: auto-recover on host failure ----------
resource "aws_cloudwatch_metric_alarm" "recover" {
  for_each            = var.vm_instance_ids
  alarm_name          = "${var.prefix}-${each.key}-auto-recover"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  dimensions          = { InstanceId = each.value }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = ["arn:aws:automate:${var.region}:ec2:recover", var.alerts_topic_arn]
}

# ---------- budget at the variant cap ($40/month) ----------
resource "aws_budgets_budget" "monthly" {
  name         = "${var.prefix}-monthly-${var.monthly_budget_usd}usd"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = var.alert_email == "" ? [] : [var.alert_email]
      subscriber_sns_topic_arns  = [var.alerts_topic_arn]
    }
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = var.alert_email == "" ? [] : [var.alert_email]
    subscriber_sns_topic_arns  = [var.alerts_topic_arn]
  }
}

# ---------- daily EBS snapshots of every DB data volume, kept 14 days ----------
resource "aws_dlm_lifecycle_policy" "db" {
  description        = "${var.prefix} daily DB volume snapshots ${var.backup_retention_days}d" # only [0-9A-Za-z _-] allowed
  execution_role_arn = var.dlm_role_arn
  state              = "ENABLED"
  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Snapshot = "${var.prefix}-db" }
    schedule {
      name      = "daily-${var.backup_retention_days}d"
      copy_tags = true
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["03:00"]
      }
      retain_rule {
        interval      = var.backup_retention_days
        interval_unit = "DAYS"
      }
      tags_to_add = { SnapshotCreator = "dlm", Project = var.prefix }
    }
  }
}

# ---------- CloudWatch dashboard: LB + nodes ----------
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.prefix}-overview"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "ALB requests and 5xx per minute", region = var.region, stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
            [".", "HTTPCode_ELB_5XX_Count", ".", "."],
          ]
          annotations = { horizontal = [{ label = "5xx alarm", value = var.alert_5xx_per_min }] }
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title   = "ALB target response time p95 (s)", region = var.region, period = 60
          metrics = [["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p95" }]]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "Healthy / unhealthy targets", region = var.region, stat = "Minimum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix],
            [".", "UnHealthyHostCount", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "CPU % (alarm at ${var.alert_cpu_pct})", region = var.region, stat = "Average", period = 300
          metrics = concat(
            [["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", var.agents_asg_name, { label = "agents ASG" }]],
            [for k, id in var.vm_instance_ids : ["AWS/EC2", "CPUUtilization", "InstanceId", id, { label = k }]]
          )
          annotations = { horizontal = [{ label = "CPU alarm", value = var.alert_cpu_pct }] }
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title   = "Agent ASG size", region = var.region, stat = "Average", period = 60
          metrics = [["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", var.agents_asg_name]]
        }
      },
    ]
  })
}

