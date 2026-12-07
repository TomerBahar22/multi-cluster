# EKS cluster, Spot node group, add-ons; API reachable only from my IP and GKE's NAT IP

terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws  = { source = "hashicorp/aws", version = "~> 6.0" }
    http = { source = "hashicorp/http", version = "~> 3.0" }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { Terraform = "true", Project = var.project_name }
  }
}

data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.eks_cluster_name
  kubernetes_version = var.kubernetes_version

  endpoint_public_access       = true
  endpoint_public_access_cidrs = ["${chomp(data.http.my_ip.response_body)}/32", "${var.gcp_nat_ip}/32"] # me + GKE istiod
  endpoint_private_access      = true

  addons = {
    vpc-cni = {
      most_recent    = true
      before_compute = true
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true" # more pods per node
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    kube-proxy             = { most_recent = true, before_compute = true }
    coredns                = { most_recent = true }
    eks-pod-identity-agent = { most_recent = true, before_compute = true }
  }

  vpc_id                   = var.vpc_id
  subnet_ids               = var.private_subnet_ids
  control_plane_subnet_ids = var.private_subnet_ids

  node_security_group_additional_rules = {
    istio_webhook = {
      description                   = "API server to istiod webhook"
      protocol                      = "tcp"
      from_port                     = 15017
      to_port                       = 15017
      type                          = "ingress"
      source_cluster_security_group = true
    }
    from_gcp = {
      description = "GCP nodes/pods over the VPN (ztunnel 15008, tests)"
      protocol    = "-1"
      from_port   = 0
      to_port     = 0
      type        = "ingress"
      cidr_blocks = [var.gcp_subnet_cidr, var.gcp_pods_cidr]
    }
  }

  eks_managed_node_groups = {
    default = {
      min_size       = 2
      max_size       = 3
      desired_size   = 2
      instance_types = var.node_instance_types
      capacity_type  = "SPOT"
      disk_size      = 50
    }
  }

  enable_cluster_creator_admin_permissions = false
  access_entries = {
    admin = {
      principal_arn = var.admin_principal_arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }
}

variable "project_name" { type = string }
variable "aws_region" { type = string }
variable "eks_cluster_name" { type = string }
variable "gcp_subnet_cidr" { type = string }
variable "gcp_pods_cidr" { type = string }
variable "vpc_id" { type = string }
variable "private_subnet_ids" { type = list(string) }
variable "gcp_nat_ip" { type = string }

variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

variable "node_instance_types" {
  type    = list(string)
  default = ["t3.large", "m5.large", "m6i.large"] # 8 GiB Spot types
}

variable "admin_principal_arn" {
  type    = string
  default = "arn:aws:iam::596451157577:user/tomer-labtop-cli"
}
