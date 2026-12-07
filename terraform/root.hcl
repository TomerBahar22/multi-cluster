# Shared by every unit: S3 backend + all settings in one place

remote_state {
  backend = "s3"
  generate = {
    path      = "backend.tf"
    if_exists = "overwrite_terragrunt"
  }
  config = {
    bucket       = "tomer-terraform-eks-tfstate"
    key          = "multicluster/${path_relative_to_include()}/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

inputs = {
  project_name = "multicluster"

  # AWS
  aws_region       = "eu-north-1"
  aws_azs          = ["eu-north-1a", "eu-north-1b"]
  aws_vpc_cidr     = "10.0.0.0/16"
  eks_cluster_name = "mc-eks"

  # GCP (CIDRs must not overlap with AWS)
  gcp_project_id    = "CHANGE_ME"
  gcp_region        = "europe-north1"
  gcp_zone          = "europe-north1-a"
  gcp_subnet_cidr   = "10.20.0.0/20"
  gcp_pods_cidr     = "10.24.0.0/14"
  gcp_services_cidr = "10.28.0.0/20"
  gke_master_cidr   = "172.16.0.0/28"
  gke_cluster_name  = "mc-gke"
}
