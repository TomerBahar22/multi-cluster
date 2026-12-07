# AWS VPC with one NAT gateway (its IP is allowed on the GKE API)

terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { Terraform = "true", Project = var.project_name }
  }
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = "${var.project_name}-vpc"
  cidr = var.aws_vpc_cidr
  azs  = var.aws_azs

  private_subnets = ["10.0.16.0/20", "10.0.32.0/20"] # big: VPC CNI gives every pod a VPC IP
  public_subnets  = ["10.0.0.0/24", "10.0.1.0/24"]

  enable_nat_gateway   = true
  single_nat_gateway   = true # one NAT to keep cost down
  enable_dns_hostnames = true

  public_subnet_tags = { "kubernetes.io/role/elb" = "1" } # for the weather app ALB later
}

variable "project_name" { type = string }
variable "aws_region" { type = string }
variable "aws_azs" { type = list(string) }
variable "aws_vpc_cidr" { type = string }

output "vpc_id" { value = module.vpc.vpc_id }
output "private_subnet_ids" { value = module.vpc.private_subnets }
output "private_route_table_ids" { value = module.vpc.private_route_table_ids }
output "nat_public_ips" { value = module.vpc.nat_public_ips }
