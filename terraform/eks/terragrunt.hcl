# eks: needs the AWS VPC and the GKE NAT IP (mocks only for plan before they exist)
include "root" {
  path = find_in_parent_folders("root.hcl")
}

dependency "aws_network" {
  config_path = "../aws-network"
  mock_outputs = {
    vpc_id             = "vpc-00000000"
    private_subnet_ids = ["subnet-00000000", "subnet-11111111"]
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

dependency "gcp_network" {
  config_path = "../gcp-network"
  mock_outputs = {
    nat_ip = "203.0.113.10"
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

inputs = {
  vpc_id             = dependency.aws_network.outputs.vpc_id
  private_subnet_ids = dependency.aws_network.outputs.private_subnet_ids
  gcp_nat_ip         = dependency.gcp_network.outputs.nat_ip
}
