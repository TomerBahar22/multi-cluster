# Site-to-site VPN AWS <-> GCP: 2 IPsec tunnels, routes exchanged over BGP

terraform {
  required_version = ">= 1.10.0"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    google = { source = "hashicorp/google", version = "~> 7.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { Terraform = "true", Project = var.project_name }
  }
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}

locals {
  aws_asn = 64512
  gcp_asn = 65010
  # tunnel inside /30s: AWS gets .1, GCP gets .2
  tunnels = {
    t1 = { inside_cidr = "169.254.21.0/30", aws_ip = "169.254.21.1", gcp_ip = "169.254.21.2", peer_if = 0 }
    t2 = { inside_cidr = "169.254.22.0/30", aws_ip = "169.254.22.1", gcp_ip = "169.254.22.2", peer_if = 1 }
  }
}

resource "random_password" "psk" {
  for_each = local.tunnels
  length   = 40
  special  = false # AWS allows only letters/digits/._
}

# --- GCP gateway + router (AWS needs the gateway IP first) ---

resource "google_compute_ha_vpn_gateway" "this" {
  name    = "${var.project_name}-ha-vpn"
  region  = var.gcp_region
  network = var.gcp_network_id
}

resource "google_compute_router" "vpn" {
  name    = "${var.project_name}-vpn-router"
  region  = var.gcp_region
  network = var.gcp_network_id
  bgp {
    asn = local.gcp_asn # advertises all subnet ranges, incl. GKE pods
  }
}

# --- AWS side ---

resource "aws_vpn_gateway" "this" {
  vpc_id          = var.aws_vpc_id
  amazon_side_asn = local.aws_asn
}

resource "aws_vpn_gateway_route_propagation" "private" {
  count          = length(var.aws_private_route_table_ids)
  vpn_gateway_id = aws_vpn_gateway.this.id
  route_table_id = var.aws_private_route_table_ids[count.index] # GCP routes land here
}

resource "aws_customer_gateway" "gcp" {
  bgp_asn    = local.gcp_asn
  ip_address = google_compute_ha_vpn_gateway.this.vpn_interfaces[0].ip_address
  type       = "ipsec.1"
}

resource "aws_vpn_connection" "gcp" {
  vpn_gateway_id        = aws_vpn_gateway.this.id
  customer_gateway_id   = aws_customer_gateway.gcp.id
  type                  = "ipsec.1"
  static_routes_only    = false # BGP
  tunnel1_inside_cidr   = local.tunnels.t1.inside_cidr
  tunnel1_preshared_key = "k${random_password.psk["t1"].result}" # must not start with 0
  tunnel1_ike_versions  = ["ikev2"]
  tunnel2_inside_cidr   = local.tunnels.t2.inside_cidr
  tunnel2_preshared_key = "k${random_password.psk["t2"].result}"
  tunnel2_ike_versions  = ["ikev2"]
}

# --- GCP tunnels + BGP peers to the 2 AWS endpoints ---

resource "google_compute_external_vpn_gateway" "aws" {
  name            = "${var.project_name}-aws-peer"
  redundancy_type = "TWO_IPS_REDUNDANCY"
  interface {
    id         = 0
    ip_address = aws_vpn_connection.gcp.tunnel1_address
  }
  interface {
    id         = 1
    ip_address = aws_vpn_connection.gcp.tunnel2_address
  }
}

resource "google_compute_vpn_tunnel" "this" {
  for_each                        = local.tunnels
  name                            = "${var.project_name}-${each.key}"
  region                          = var.gcp_region
  vpn_gateway                     = google_compute_ha_vpn_gateway.this.id
  vpn_gateway_interface           = 0
  peer_external_gateway           = google_compute_external_vpn_gateway.aws.id
  peer_external_gateway_interface = each.value.peer_if
  shared_secret                   = "k${random_password.psk[each.key].result}"
  router                          = google_compute_router.vpn.id
  ike_version                     = 2
}

resource "google_compute_router_interface" "this" {
  for_each   = local.tunnels
  name       = "${var.project_name}-if-${each.key}"
  region     = var.gcp_region
  router     = google_compute_router.vpn.name
  ip_range   = "${each.value.gcp_ip}/30"
  vpn_tunnel = google_compute_vpn_tunnel.this[each.key].name
}

resource "google_compute_router_peer" "this" {
  for_each        = local.tunnels
  name            = "${var.project_name}-peer-${each.key}"
  region          = var.gcp_region
  router          = google_compute_router.vpn.name
  interface       = google_compute_router_interface.this[each.key].name
  peer_ip_address = each.value.aws_ip
  peer_asn        = local.aws_asn
}

# AWS nodes + pods (VPC IPs) into GCP; the AWS-side rule is in ../eks
resource "google_compute_firewall" "from_aws" {
  name          = "${var.project_name}-from-aws"
  network       = var.gcp_network_id
  source_ranges = [var.aws_vpc_cidr]
  allow { protocol = "tcp" }
  allow { protocol = "udp" }
  allow { protocol = "icmp" }
}

variable "project_name" { type = string }
variable "aws_region" { type = string }
variable "aws_vpc_cidr" { type = string }
variable "gcp_project_id" { type = string }
variable "gcp_region" { type = string }
variable "aws_vpc_id" { type = string }
variable "aws_private_route_table_ids" { type = list(string) }
variable "gcp_network_id" { type = string }
