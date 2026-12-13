# Private DNS: the app connects to db-primary.<prefix>.internal, so a failover
# only has to move this record (ops/db-failover.sh), not redeploy the app.
resource "aws_route53_zone" "private" {
  name    = local.private_zone
  comment = "${var.prefix} internal names"
  vpc {
    vpc_id = module.network.vpc_id
  }
}

locals {
  dns_records = {
    "db-primary" = module.database.primary_ip
    "db-replica" = module.database.private_ips["pg_b"]
    "pg-a"       = module.database.private_ips["pg_a"]
    "pg-b"       = module.database.private_ips["pg_b"]
    "clickhouse" = module.clickhouse.private_ip
    "k3s-server" = module.k3s.server_private_ip
  }
}

resource "aws_route53_record" "internal" {
  for_each = local.dns_records
  zone_id  = aws_route53_zone.private.zone_id
  name     = "${each.key}.${local.private_zone}"
  type     = "A"
  ttl      = 30
  records  = [each.value]
  lifecycle {
    # db-primary / db-replica are moved by the failover script
    ignore_changes = [records]
  }
}
