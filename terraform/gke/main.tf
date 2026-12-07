# GKE Standard (zonal, private Spot nodes); API reachable only from my IP and EKS's NAT IP

terraform {
  required_version = ">= 1.10.0"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
    http   = { source = "hashicorp/http", version = "~> 3.0" }
  }
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}

data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"
}

locals {
  authorized = concat(
    [{ name = "admin", cidr = "${chomp(data.http.my_ip.response_body)}/32" }],
    [for i, ip in var.aws_nat_ips : { name = "eks-nat-${i}", cidr = "${ip}/32" }], # EKS istiod + Argo CD
  )
}

resource "google_service_account" "nodes" {
  account_id = "${var.gke_cluster_name}-nodes"
}

resource "google_project_iam_member" "nodes" {
  for_each = toset(["roles/logging.logWriter", "roles/monitoring.metricWriter", "roles/monitoring.viewer"])
  project  = var.gcp_project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_container_cluster" "this" {
  name                     = var.gke_cluster_name
  location                 = var.gcp_zone # zonal = covered by the GKE free tier
  network                  = var.network_name
  subnetwork               = var.subnet_name
  remove_default_node_pool = true
  initial_node_count       = 1
  deletion_protection      = false # torn down daily
  datapath_provider        = "LEGACY_DATAPATH" # standard datapath for istio-cni

  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = var.gke_master_cidr
  }

  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = local.authorized
      content {
        display_name = cidr_blocks.value.name
        cidr_block   = cidr_blocks.value.cidr
      }
    }
  }

  workload_identity_config {
    workload_pool = "${var.gcp_project_id}.svc.id.goog"
  }
}

resource "google_container_node_pool" "default" {
  name       = "default"
  cluster    = google_container_cluster.this.id
  location   = var.gcp_zone
  node_count = 2

  node_config {
    machine_type    = "e2-standard-2"
    spot            = true
    disk_size_gb    = 50
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    workload_metadata_config { mode = "GKE_METADATA" }
  }
}

# private cluster: control plane -> istiod webhook (only 443/10250 open by default)
resource "google_compute_firewall" "master_to_istiod" {
  name          = "${var.gke_cluster_name}-master-istiod"
  network       = var.network_name
  source_ranges = [var.gke_master_cidr]

  allow {
    protocol = "tcp"
    ports    = ["15017"]
  }
}

variable "gcp_project_id" { type = string }
variable "gcp_region" { type = string }
variable "gcp_zone" { type = string }
variable "gke_cluster_name" { type = string }
variable "gke_master_cidr" { type = string }
variable "network_name" { type = string }
variable "subnet_name" { type = string }
variable "aws_nat_ips" { type = list(string) }
