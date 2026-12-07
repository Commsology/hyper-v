locals {
  userdata_template = coalesce(var.userdata_template, "${path.module}/../userdata.ps1.tmpl")

  # The template is rendered like provision.sh does: the password has its
  # single quotes doubled for PowerShell, and lines end in CRLF.
  user_data = sensitive(replace(
    replace(
      replace(
        file(local.userdata_template),
        "__WIN_PASSWORD__", replace(var.win_admin_password, "'", "''")
      ),
      "__SSH_PUBLIC_KEY__", trimspace(var.ssh_public_key)
    ),
    "/\r?\n/", "\r\n"
  ))

  # Newest available stock image: the highest numeric suffix after the prefix.
  node_images = {
    for i in data.ibm_is_images.stock.images :
    try(tonumber(trimprefix(i.name, var.node_image_prefix)), 0) => i.id
    if i.status == "available" && startswith(i.name, var.node_image_prefix)
  }
  dc_images = {
    for i in data.ibm_is_images.stock.images :
    try(tonumber(trimprefix(i.name, var.dc_image_prefix)), 0) => i.id
    if i.status == "available" && startswith(i.name, var.dc_image_prefix)
  }
  node_image_id = coalesce(var.node_image_id, try(local.node_images[max(keys(local.node_images)...)], null), "none")
  dc_image_id   = coalesce(var.dc_image_id, try(local.dc_images[max(keys(local.dc_images)...)], null), "none")

  # Distinct node zones, in order: eu-de-1 -> subnet 10.10.0.0/24, cluster IP 10.10.0.50.
  node_zone_list = distinct(var.node_zones)
  zone_number    = { for z in distinct(concat(var.zones, var.node_zones)) : z => tonumber(element(split("-", z), length(split("-", z)) - 1)) - 1 }
  zone_cidr      = { for z in local.node_zone_list : z => "10.10.${local.zone_number[z]}.0/24" }
  cluster_ip     = { for z in local.node_zone_list : z => "10.10.${local.zone_number[z]}.50" }
  # The node that answers for each cluster IP: the first node in that zone.
  cluster_node = { for z in local.node_zone_list : z => index(var.node_zones, z) }

  mgmt_requested = var.mgmt_zone != "" || var.witness_vsi
  mgmt_input     = var.mgmt_zone != "" ? var.mgmt_zone : "auto"
  free_zones     = [for z in var.zones : z if !contains(local.node_zone_list, z)]
  mgmt_zone = !local.mgmt_requested ? null : (
    local.mgmt_input != "auto" ? local.mgmt_input : (
      length(local.free_zones) > 0 ? local.free_zones[0] : var.node_zones[0]
    )
  )
  # One public gateway fits a zone: a management subnet in a node zone shares that zone's gateway.
  mgmt_own_pgw = local.mgmt_requested && !contains(local.node_zone_list, coalesce(local.mgmt_zone, "none"))

  dc_subnet_id = local.mgmt_requested ? ibm_is_subnet.mgmt[0].id : ibm_is_subnet.zone[var.node_zones[0]].id
  dc_zone      = local.mgmt_requested ? local.mgmt_zone : var.node_zones[0]

  use_tgw = var.tgw_id != ""

  routes_default = {
    for pair in setproduct(local.node_zone_list, var.zones) :
    "${pair[0]}/${pair[1]}" => { node_zone = pair[0], zone = pair[1] }
  }
}
