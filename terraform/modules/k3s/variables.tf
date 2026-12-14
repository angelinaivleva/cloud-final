variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "app_subnet_ids" { type = list(string) }
variable "app_cidrs" { type = list(string) }
variable "node_sg_id" { type = string }
variable "server_profile" { type = string }
variable "agent_profile" { type = string }
variable "target_group_arn" { type = string }
variable "backups_bucket" { type = string }
variable "ecr_registry" { type = string }
variable "app_namespace" { type = string }
variable "private_zone" { type = string }
variable "k3s_channel" {
  type    = string
  default = "v1.33"
}
variable "server_instance_type" {
  type    = string
  default = "t4g.medium"
}
variable "agent_instance_types" {
  type    = list(string)
  default = ["t4g.small", "t4g.medium"]
}
variable "agent_min" {
  type    = number
  default = 2
}
variable "agent_max" {
  type    = number
  default = 4
}
variable "node_cpu_target" {
  type        = number
  description = "Target tracking CPU % for the agent ASG (spiky traffic -> target tracking)."
}
variable "traefik_node_port" {
  type    = number
  default = 30080
}
