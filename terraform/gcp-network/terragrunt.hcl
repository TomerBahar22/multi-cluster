# gcp-network: no dependencies, applied first
include "root" {
  path = find_in_parent_folders("root.hcl")
}
