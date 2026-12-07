# vpn: needs both VPCs
include "root" {
  path = find_in_parent_folders("root.hcl")
}

dependency "aws_network" {
  config_path = "../aws-network"
  mock_outputs = {
    vpc_id                  = "vpc-00000000"
    private_route_table_ids = ["rtb-00000000"]
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

dependency "gcp_network" {
  config_path = "../gcp-network"
  mock_outputs = {
    network_id = "projects/mock/global/networks/multicluster-vpc"
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

inputs = {
  aws_vpc_id                  = dependency.aws_network.outputs.vpc_id
  aws_private_route_table_ids = dependency.aws_network.outputs.private_route_table_ids
  gcp_network_id              = dependency.gcp_network.outputs.network_id
}
