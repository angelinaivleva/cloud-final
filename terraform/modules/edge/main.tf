# Internet-facing ALB in both public subnets -> Traefik NodePort on every k3s node.
variable "prefix" { type = string }
variable "vpc_id" { type = string }
variable "public_subnet_ids" { type = list(string) }
variable "alb_sg_id" { type = string }
variable "traefik_node_port" {
  type    = number
  default = 30080
}
variable "domain_name" {
  type        = string
  default     = ""
  description = "Optional public hostname with a Route 53 public zone. Empty = self-signed certificate imported into ACM."
}
variable "route53_zone_id" {
  type    = string
  default = ""
}

resource "aws_lb" "this" {
  name                       = "${substr(var.prefix, 0, 28)}-alb" # ALB names max 32 chars
  load_balancer_type         = "application"
  internal                   = false
  security_groups            = [var.alb_sg_id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  idle_timeout               = 60
  tags                       = { Name = "${var.prefix}-alb" }
}

resource "aws_lb_target_group" "traefik" {
  name                 = "${substr(var.prefix, 0, 29)}-tg"
  port                 = var.traefik_node_port
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  target_type          = "instance"
  deregistration_delay = 30
  health_check {
    path                = "/readyz" # app readiness through Traefik: DB + storage reachable
    matcher             = "200"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
  tags = { Name = "${var.prefix}-tg" }
}

# ---------- TLS certificate ----------
resource "tls_private_key" "self" {
  count       = var.domain_name == "" ? 1 : 0
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "self" {
  count           = var.domain_name == "" ? 1 : 0
  private_key_pem = tls_private_key.self[0].private_key_pem
  subject {
    common_name  = aws_lb.this.dns_name
    organization = var.prefix
  }
  dns_names             = [aws_lb.this.dns_name]
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
}

resource "aws_acm_certificate" "self" {
  count            = var.domain_name == "" ? 1 : 0
  private_key      = tls_private_key.self[0].private_key_pem
  certificate_body = tls_self_signed_cert.self[0].cert_pem
  tags             = { Name = "${var.prefix}-selfsigned" }
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_acm_certificate" "public" {
  count             = var.domain_name == "" ? 0 : 1
  domain_name       = var.domain_name
  validation_method = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "validation" {
  for_each = var.domain_name == "" ? {} : {
    for o in aws_acm_certificate.public[0].domain_validation_options : o.domain_name => o
  }
  zone_id = var.route53_zone_id
  name    = each.value.resource_record_name
  type    = each.value.resource_record_type
  records = [each.value.resource_record_value]
  ttl     = 60
}

resource "aws_acm_certificate_validation" "public" {
  count                   = var.domain_name == "" ? 0 : 1
  certificate_arn         = aws_acm_certificate.public[0].arn
  validation_record_fqdns = [for r in aws_route53_record.validation : r.fqdn]
}

resource "aws_route53_record" "app" {
  count   = var.domain_name == "" ? 0 : 1
  zone_id = var.route53_zone_id
  name    = var.domain_name
  type    = "A"
  alias {
    name                   = aws_lb.this.dns_name
    zone_id                = aws_lb.this.zone_id
    evaluate_target_health = true
  }
}

locals {
  cert_arn = var.domain_name == "" ? aws_acm_certificate.self[0].arn : aws_acm_certificate_validation.public[0].certificate_arn
}

# ---------- listeners ----------
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = local.cert_arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.traefik.arn
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

output "alb_dns_name" { value = aws_lb.this.dns_name }
output "alb_arn_suffix" { value = aws_lb.this.arn_suffix }
output "target_group_arn" { value = aws_lb_target_group.traefik.arn }
output "target_group_arn_suffix" { value = aws_lb_target_group.traefik.arn_suffix }
output "app_url" { value = var.domain_name == "" ? "https://${aws_lb.this.dns_name}" : "https://${var.domain_name}" }
