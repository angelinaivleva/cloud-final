# Security groups chained by reference (not by CIDR):
#   internet -> alb-sg :443/:80
#   alb-sg   -> node-sg :30080 (Traefik NodePort)
#   node-sg  -> db-sg :5432 (+ exporters), ch-sg :8123/:9000 (+ metrics)
#   db-sg    -> db-sg :5432 (streaming replication)
# No security group opens port 22: admin access is SSM Session Manager only.
variable "prefix" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "traefik_node_port" {
  type    = number
  default = 30080
}

resource "aws_security_group" "alb" {
  name        = "${var.prefix}-alb-sg"
  description = "Public ALB"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-alb-sg" }
}

resource "aws_security_group" "node" {
  name        = "${var.prefix}-node-sg"
  description = "k3s server and agents (app tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-node-sg" }
}

resource "aws_security_group" "db" {
  name        = "${var.prefix}-db-sg"
  description = "Self-hosted PostgreSQL primary and replica (data tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-db-sg" }
}

resource "aws_security_group" "ch" {
  name        = "${var.prefix}-ch-sg"
  description = "ClickHouse analytics node (data tier)"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-ch-sg" }
}

# ---- ALB ----
resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from the internet"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from the internet (redirected to HTTPS)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "alb_to_nodes" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To Traefik NodePort on the nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = var.traefik_node_port
  to_port                      = var.traefik_node_port
}

# ---- nodes ----
resource "aws_vpc_security_group_ingress_rule" "node_from_alb" {
  security_group_id            = aws_security_group.node.id
  description                  = "Traefik NodePort from the ALB only"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = var.traefik_node_port
  to_port                      = var.traefik_node_port
}

resource "aws_vpc_security_group_ingress_rule" "node_from_node" {
  security_group_id            = aws_security_group.node.id
  description                  = "Cluster traffic between nodes (API 6443, kubelet, flannel VXLAN, etcd)"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_egress_rule" "node_all" {
  security_group_id = aws_security_group.node.id
  description       = "Egress via NAT (ECR, SSM, packages) and to the data tier"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# ---- PostgreSQL ----
locals {
  db_from_nodes = { postgres = 5432, node_exporter = 9100, postgres_exporter = 9187 }
  ch_from_nodes = { http = 8123, native = 9000, metrics = 9363, node_exporter = 9100 }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_nodes" {
  for_each                     = local.db_from_nodes
  security_group_id            = aws_security_group.db.id
  description                  = "${each.key} from k3s nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
}

resource "aws_vpc_security_group_ingress_rule" "db_replication" {
  security_group_id            = aws_security_group.db.id
  description                  = "Streaming replication / pg_rewind between primary and replica"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "db_https" {
  security_group_id = aws_security_group.db.id
  description       = "HTTPS: SSM, S3 (pgBackRest), PGDG packages"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "db_http" {
  security_group_id = aws_security_group.db.id
  description       = "HTTP: Ubuntu apt mirrors"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_egress_rule" "db_to_db" {
  security_group_id            = aws_security_group.db.id
  description                  = "Replica to primary 5432"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "db_dns_ntp" {
  for_each          = { dns = 53, ntp = 123 }
  security_group_id = aws_security_group.db.id
  description       = "${each.key} inside the VPC"
  cidr_ipv4         = var.vpc_cidr
  ip_protocol       = "udp"
  from_port         = each.value
  to_port           = each.value
}

# ---- ClickHouse ----
resource "aws_vpc_security_group_ingress_rule" "ch_from_nodes" {
  for_each                     = local.ch_from_nodes
  security_group_id            = aws_security_group.ch.id
  description                  = "${each.key} from k3s nodes"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
}

resource "aws_vpc_security_group_egress_rule" "ch_web" {
  for_each          = { https = 443, http = 80 }
  security_group_id = aws_security_group.ch.id
  description       = "${each.key}: SSM, S3 backups, packages"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
}

resource "aws_vpc_security_group_egress_rule" "ch_dns_ntp" {
  for_each          = { dns = 53, ntp = 123 }
  security_group_id = aws_security_group.ch.id
  description       = "${each.key} inside the VPC"
  cidr_ipv4         = var.vpc_cidr
  ip_protocol       = "udp"
  from_port         = each.value
  to_port           = each.value
}

output "alb_sg_id" { value = aws_security_group.alb.id }
output "node_sg_id" { value = aws_security_group.node.id }
output "db_sg_id" { value = aws_security_group.db.id }
output "ch_sg_id" { value = aws_security_group.ch.id }
