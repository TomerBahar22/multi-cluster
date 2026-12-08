# Route 53 failover: EKS PRIMARY, GKE SECONDARY (pilot light, scaled up by the dr-watcher), each with a health check
# The LB addresses come from Kubernetes, so bootstrap.sh applies this unit after the LBs exist (empty = nothing created)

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

locals {
  enabled = var.eks_lb_hostname != "" && var.gke_lb_ip != ""
  fqdn    = "${var.app_host}.${var.hosted_zone}"
}

data "aws_route53_zone" "this" {
  name = var.hosted_zone
}

# NLB name = first part of its hostname; needed for its alias zone ID
data "aws_lb" "eks" {
  count = local.enabled ? 1 : 0
  name  = split("-", var.eks_lb_hostname)[0]
}

resource "aws_route53_health_check" "eks" {
  count             = local.enabled ? 1 : 0
  fqdn              = var.eks_lb_hostname
  type              = "HTTP"
  port              = 80
  resource_path     = "/healthz"
  failure_threshold = 3
  request_interval  = 30
  tags              = { Name = "${local.fqdn}-eks" }
}

resource "aws_route53_health_check" "gke" {
  count             = local.enabled ? 1 : 0
  ip_address        = var.gke_lb_ip
  type              = "HTTP"
  port              = 80
  resource_path     = "/healthz"
  failure_threshold = 2
  request_interval  = 10 # fast: GKE turns healthy soon after the watcher scales it up
  tags              = { Name = "${local.fqdn}-gke" }
}

resource "aws_route53_record" "eks" {
  count           = local.enabled ? 1 : 0
  zone_id         = data.aws_route53_zone.this.zone_id
  name            = local.fqdn
  type            = "A"
  set_identifier  = "eks"
  health_check_id = aws_route53_health_check.eks[0].id

  failover_routing_policy { type = "PRIMARY" }

  alias {
    name                   = var.eks_lb_hostname
    zone_id                = data.aws_lb.eks[0].zone_id
    evaluate_target_health = false # the health check above decides
  }
}

resource "aws_route53_record" "gke" {
  count           = local.enabled ? 1 : 0
  zone_id         = data.aws_route53_zone.this.zone_id
  name            = local.fqdn
  type            = "A"
  ttl             = 60 # low TTL = clients notice a failover fast
  records         = [var.gke_lb_ip]
  set_identifier  = "gke"
  health_check_id = aws_route53_health_check.gke[0].id

  failover_routing_policy { type = "SECONDARY" }
}

variable "project_name" { type = string }
variable "aws_region" { type = string }

variable "hosted_zone" {
  type    = string
  default = "tomerbahar.click"
}

variable "app_host" {
  type    = string
  default = "weather-mc"
}

# set by bootstrap.sh (TF_VAR_*) once the ingress LBs exist
variable "eks_lb_hostname" {
  type    = string
  default = ""
}

variable "gke_lb_ip" {
  type    = string
  default = ""
}

output "url" { value = "http://${local.fqdn}" }
