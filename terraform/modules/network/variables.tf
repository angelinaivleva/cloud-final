variable "prefix" { type = string }
variable "vpc_cidr" { type = string }
variable "azs" {
  type        = list(string)
  description = "Exactly two availability zones."
}
variable "nat_instance_type" {
  type    = string
  default = "t4g.nano"
}
variable "backup_retention_days" { type = number }
