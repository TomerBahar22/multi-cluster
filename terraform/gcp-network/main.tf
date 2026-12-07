# GCP VPC, GKE subnet (pod/service ranges) and Cloud NAT with a fixed IP (allowed on the EKS API)

terraform {
  required_version = ">= 1.10.0"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}

resource "google_project_service" "apis" {
  for_each           = toset(["compute.googleapis.com", "container.googleapis.com"])
  service            = each.value
  disable_on_destroy = false # re-enabling is slow
}

resource "google_compute_network" "this" {
  name                    = "${var.project_name}-vpc"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.apis]
}

resource "google_compute_subnetwork" "gke" {
  name                     = "${var.project_name}-gke"
  network                  = google_compute_network.this.id
  region                   = var.gcp_region
  ip_cidr_range            = var.gcp_subnet_cidr
  private_ip_google_access = true

  # VPC-native: pods get real VPC IPs, advertised to AWS over BGP
  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = var.gcp_pods_cidr
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = var.gcp_services_cidr
  }
}

resource "google_compute_address" "nat" {
  name   = "${var.project_name}-nat-ip"
  region = var.gcp_region
}

resource "google_compute_router" "nat" {
  name    = "${var.project_name}-nat-router"
  region  = var.gcp_region
  network = google_compute_network.this.id
}

resource "google_compute_router_nat" "this" {
  name                               = "${var.project_name}-nat"
  router                             = google_compute_router.nat.name
  region                             = var.gcp_region
  nat_ip_allocate_option             = "MANUAL_ONLY"
  nat_ips                            = [google_compute_address.nat.self_link]
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
}

variable "project_name" { type = string }
variable "gcp_project_id" { type = string }
variable "gcp_region" { type = string }
variable "gcp_subnet_cidr" { type = string }
variable "gcp_pods_cidr" { type = string }
variable "gcp_services_cidr" { type = string }

output "network_id" { value = google_compute_network.this.id }
output "network_name" { value = google_compute_network.this.name }
output "subnet_name" { value = google_compute_subnetwork.gke.name }
output "nat_ip" { value = google_compute_address.nat.address }
