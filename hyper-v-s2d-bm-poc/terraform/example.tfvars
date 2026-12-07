# Copy to terraform.tfvars (ignored by git). Never put the password here:
# set TF_VAR_win_admin_password in the environment, or mark the variable
# sensitive in Schematics.
prefix         = "poc-s2d-bm"
region         = "eu-de"
resource_group = "poc-s2d-bm-rg"
node_zones     = ["eu-de-1", "eu-de-2"]
# mgmt_zone    = "auto"
# witness_vsi  = true
# tgw_id       = "<transit gateway ID>"
