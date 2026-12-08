# dns: no dependencies; bootstrap.sh re-applies it with the LB addresses
include "root" {
  path = find_in_parent_folders("root.hcl")
}
