# Only non-secret identifiers are output (no passwords, no keys).
output "app_url" { value = module.edge.app_url }
output "alb_dns_name" { value = module.edge.alb_dns_name }
output "ecr_repository_url" { value = module.storage.ecr_repository_url }
output "buckets" { value = module.storage.bucket_names }
output "k3s_server_instance_id" { value = module.k3s.server_instance_id }
output "agents_asg_name" { value = module.k3s.agents_asg_name }
output "postgres_instance_ids" { value = module.database.instance_ids }
output "postgres_private_ips" { value = module.database.private_ips }
output "clickhouse_instance_id" { value = module.clickhouse.instance_id }
output "nat_instance_id" { value = module.network.nat_instance_id }
output "private_zone_id" { value = aws_route53_zone.private.zone_id }
output "private_zone" { value = local.private_zone }
output "github_deploy_role_arn" { value = module.iam.github_role_arn }
output "subnets" {
  value = {
    public = module.network.public_cidrs
    app    = module.network.app_cidrs
    data   = module.network.data_cidrs
  }
}
