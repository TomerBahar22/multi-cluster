# gke: needs the GCP VPC and the EKS NAT IP (mocks only for plan before they exist)
include "root" {
  path = find_in_parent_folders("root.hcl")
}

dependency "gcp_network" {
  config_path = "../gcp-network"
  mock_outputs = {
    network_name = "multicluster-vpc"
    subnet_name  = "multicluster-gke"
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

dependency "aws_network" {
  config_path = "../aws-network"
  mock_outputs = {
    nat_public_ips = ["203.0.113.20"]
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

inputs = {
  network_name = dependency.gcp_network.outputs.network_name
  subnet_name  = dependency.gcp_network.outputs.subnet_name
  aws_nat_ips  = dependency.aws_network.outputs.nat_public_ips
}
