# Three tiers x two zones, carved from var.vpc_cidr (10.170.0.0/16):
#   public  10.170.0.0/24  10.170.1.0/24   ALB, NAT instance
#   app     10.170.10.0/24 10.170.11.0/24  k3s server + agents (no public IPs)
#   data    10.170.20.0/24 10.170.21.0/24  PostgreSQL primary/replica, ClickHouse
locals {
  public_cidrs = [for i in range(2) : cidrsubnet(var.vpc_cidr, 8, i)]
  app_cidrs    = [for i in range(2) : cidrsubnet(var.vpc_cidr, 8, 10 + i)]
  data_cidrs   = [for i in range(2) : cidrsubnet(var.vpc_cidr, 8, 20 + i)]
}

data "aws_region" "current" {}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

# Lock down the default SG so nothing can accidentally use it.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-default-sg-unused" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-igw" }
}

resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.public_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.prefix}-public-${var.azs[count.index]}", Tier = "public" }
}

resource "aws_subnet" "app" {
  count             = 2
  vpc_id            = aws_vpc.this.id
  cidr_block        = local.app_cidrs[count.index]
  availability_zone = var.azs[count.index]
  tags              = { Name = "${var.prefix}-app-${var.azs[count.index]}", Tier = "app" }
}

resource "aws_subnet" "data" {
  count             = 2
  vpc_id            = aws_vpc.this.id
  cidr_block        = local.data_cidrs[count.index]
  availability_zone = var.azs[count.index]
  tags              = { Name = "${var.prefix}-data-${var.azs[count.index]}", Tier = "data" }
}

# ---------- routing ----------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.prefix}-rt-public" }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private tiers: default route to the NAT instance (egress only: packages,
# SSM, ECR). There is no route from the internet to these subnets.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block           = "0.0.0.0/0"
    network_interface_id = aws_instance.nat.primary_network_interface_id
  }
  tags = { Name = "${var.prefix}-rt-private" }
}

resource "aws_route_table_association" "app" {
  count          = 2
  subnet_id      = aws_subnet.app[count.index].id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "data" {
  count          = 2
  subnet_id      = aws_subnet.data[count.index].id
  route_table_id = aws_route_table.private.id
}

# Free S3 gateway endpoint: backups, attachments and ECR layers bypass the NAT.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id, aws_route_table.public.id]
  tags              = { Name = "${var.prefix}-vpce-s3" }
}

# ---------- NAT instance (ADR 0003: ~$4/month instead of a ~$35 NAT gateway) ----------
# Ubuntu 24.04 (same base as every other VM) ships iptables, so the NAT
# needs no package install on first boot: on a 512 MB t4g.nano, dnf on
# Amazon Linux 2023 stalled and the forwarding rule was never added.
data "aws_ssm_parameter" "ubuntu_arm" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id"
}

resource "aws_security_group" "nat" {
  name        = "${var.prefix}-nat-sg"
  description = "NAT instance: forwards egress from the private tiers only"
  vpc_id      = aws_vpc.this.id
  ingress {
    description = "All traffic from inside the VPC (to be NATed)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }
  egress {
    description = "Egress to the internet"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.prefix}-nat-sg" }
}

resource "aws_iam_role" "nat" {
  name = "${var.prefix}-nat-role"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "nat_ssm" {
  role       = aws_iam_role.nat.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "nat" {
  name = "${var.prefix}-nat-profile"
  role = aws_iam_role.nat.name
}

resource "aws_instance" "nat" {
  ami                         = data.aws_ssm_parameter.ubuntu_arm.value
  instance_type               = var.nat_instance_type
  subnet_id                   = aws_subnet.public[0].id
  vpc_security_group_ids      = [aws_security_group.nat.id]
  associate_public_ip_address = true
  source_dest_check           = false
  iam_instance_profile        = aws_iam_instance_profile.nat.name
  user_data_replace_on_change = true
  # No packages, no `set -e`: forwarding + MASQUERADE are applied at once,
  # and a systemd unit re-applies them on every boot.
  user_data = <<-EOT
    #!/bin/bash
    exec > >(tee -a /var/log/nat-setup.log) 2>&1
    cat > /usr/local/sbin/nat-rules.sh <<'SCRIPT'
    #!/bin/bash
    sysctl -w net.ipv4.ip_forward=1
    IFACE=$(ip -o -4 route show to default | awk '{print $5}' | head -n1)
    iptables -P FORWARD ACCEPT
    iptables -t nat -C POSTROUTING -o "$IFACE" -s ${var.vpc_cidr} -j MASQUERADE 2>/dev/null \
      || iptables -t nat -A POSTROUTING -o "$IFACE" -s ${var.vpc_cidr} -j MASQUERADE
    SCRIPT
    chmod 0755 /usr/local/sbin/nat-rules.sh
    cat > /etc/systemd/system/nat-rules.service <<'UNIT'
    [Unit]
    Description=NAT forwarding and MASQUERADE for the private subnets
    After=network-online.target
    Wants=network-online.target
    [Service]
    Type=oneshot
    ExecStart=/usr/local/sbin/nat-rules.sh
    RemainAfterExit=yes
    [Install]
    WantedBy=multi-user.target
    UNIT
    echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-nat.conf
    systemctl daemon-reload
    systemctl enable --now nat-rules.service
    iptables -t nat -S POSTROUTING
    sysctl net.ipv4.ip_forward
    systemctl disable --now ssh.socket ssh.service || true
    echo NAT-READY
  EOT
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 8
  }
  tags = { Name = "${var.prefix}-nat", Role = "nat" }
  lifecycle {
    ignore_changes = [ami]
  }
}

# ---------- second layer: network ACLs per tier ----------
resource "aws_network_acl" "public" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = aws_subnet.public[*].id
  tags       = { Name = "${var.prefix}-nacl-public" }

  ingress {
    rule_no    = 100
    protocol   = "tcp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 443
    to_port    = 443
  }
  ingress {
    rule_no    = 110
    protocol   = "tcp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 80
    to_port    = 80
  }
  ingress {
    rule_no    = 120
    protocol   = "-1"
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 0
    to_port    = 0
  }
  ingress {
    rule_no    = 125
    protocol   = "tcp"
    action     = "deny"
    cidr_block = "0.0.0.0/0"
    from_port  = 22
    to_port    = 22
  }
  ingress {
    rule_no    = 126
    protocol   = "tcp"
    action     = "deny"
    cidr_block = "0.0.0.0/0"
    from_port  = 3389
    to_port    = 3389
  }
  ingress {
    # return traffic for NAT / ALB health checks
    rule_no    = 130
    protocol   = "tcp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  ingress {
    rule_no    = 140
    protocol   = "udp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  egress {
    rule_no    = 100
    protocol   = "-1"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 0
    to_port    = 0
  }
}

resource "aws_network_acl" "app" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = aws_subnet.app[*].id
  tags       = { Name = "${var.prefix}-nacl-app" }

  ingress {
    rule_no    = 100
    protocol   = "-1"
    action     = "allow"
    cidr_block = var.vpc_cidr
    from_port  = 0
    to_port    = 0
  }
  ingress {
    rule_no    = 105
    protocol   = "tcp"
    action     = "deny"
    cidr_block = "0.0.0.0/0"
    from_port  = 22
    to_port    = 22
  }
  ingress {
    rule_no    = 106
    protocol   = "tcp"
    action     = "deny"
    cidr_block = "0.0.0.0/0"
    from_port  = 3389
    to_port    = 3389
  }
  ingress {
    # replies to egress that went out through the NAT
    rule_no    = 110
    protocol   = "tcp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  ingress {
    rule_no    = 120
    protocol   = "udp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  egress {
    rule_no    = 100
    protocol   = "-1"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 0
    to_port    = 0
  }
}

# Data tier: only the app tier (and the data tier itself) may reach the DB
# ports. Explicit DENY for DB ports from anywhere else, before the generic
# ephemeral-port rule that lets package downloads come back.
locals {
  db_ports = { postgres = 5432, ch_http = 8123, ch_native = 9000 }
  data_ingress_allow = flatten([
    for ci, cidr in concat(local.app_cidrs, local.data_cidrs) : [
      { rule_no = 100 + ci, cidr = cidr }
    ]
  ])
}

resource "aws_network_acl" "data" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = aws_subnet.data[*].id
  tags       = { Name = "${var.prefix}-nacl-data" }

  dynamic "ingress" {
    for_each = local.data_ingress_allow
    content {
      rule_no    = ingress.value.rule_no
      protocol   = "-1"
      action     = "allow"
      cidr_block = ingress.value.cidr
      from_port  = 0
      to_port    = 0
    }
  }
  dynamic "ingress" {
    for_each = values(local.db_ports)
    content {
      rule_no    = 200 + ingress.key
      protocol   = "tcp"
      action     = "deny"
      cidr_block = "0.0.0.0/0"
      from_port  = ingress.value
      to_port    = ingress.value
    }
  }
  ingress {
    rule_no    = 300
    protocol   = "tcp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  ingress {
    rule_no    = 310
    protocol   = "udp"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 1024
    to_port    = 65535
  }
  egress {
    rule_no    = 100
    protocol   = "-1"
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 0
    to_port    = 0
  }
}

# ---------- VPC flow logs (rejected traffic) to S3, kept for the retention period ----------
resource "aws_s3_bucket" "flowlogs" {
  bucket        = "${var.prefix}-flowlogs"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "flowlogs" {
  bucket                  = aws_s3_bucket.flowlogs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "flowlogs" {
  bucket = aws_s3_bucket.flowlogs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "flowlogs" {
  bucket = aws_s3_bucket.flowlogs.id
  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = var.backup_retention_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_flow_log" "rejects" {
  vpc_id               = aws_vpc.this.id
  traffic_type         = "REJECT"
  log_destination_type = "s3"
  log_destination      = aws_s3_bucket.flowlogs.arn
  tags                 = { Name = "${var.prefix}-flowlog" }
}
