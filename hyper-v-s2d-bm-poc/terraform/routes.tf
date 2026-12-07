# A VPC route does not apply inside a subnet, and the VPC does not know that a
# node answers for a cluster IP. So every cluster IP gets a /32 route to the
# node in its subnet: in each zone's view of the default routing table and,
# with a transit gateway, in an ingress table for traffic that arrives from it,
# in the zone of the destination (HV-NET-REQD-004).

locals {
  node_ip = [for n in data.ibm_is_bare_metal_server.node : n.primary_network_interface[0].primary_ip[0].address]
}

resource "ibm_is_vpc_routing_table_route" "default" {
  for_each      = local.routes_default
  vpc           = ibm_is_vpc.vpc.id
  routing_table = ibm_is_vpc.vpc.default_routing_table
  zone          = each.value.zone
  destination   = "${local.cluster_ip[each.value.node_zone]}/32"
  action        = "deliver"
  next_hop      = local.node_ip[local.cluster_node[each.value.node_zone]]
  name          = "${var.prefix}-cip-${local.zone_number[each.value.node_zone]}-${each.value.zone}"
}

resource "ibm_is_vpc_routing_table" "tgw_ingress" {
  count                         = local.use_tgw ? 1 : 0
  vpc                           = ibm_is_vpc.vpc.id
  name                          = "${var.prefix}-tgw-ingress"
  route_transit_gateway_ingress = true
}

resource "ibm_is_vpc_routing_table_route" "ingress" {
  for_each      = local.use_tgw ? local.cluster_ip : {}
  vpc           = ibm_is_vpc.vpc.id
  routing_table = ibm_is_vpc_routing_table.tgw_ingress[0].routing_table
  zone          = each.key
  destination   = "${each.value}/32"
  action        = "deliver"
  next_hop      = local.node_ip[local.cluster_node[each.key]]
  name          = "${var.prefix}-cip-${local.zone_number[each.key]}"
}

resource "ibm_tg_connection" "vpc" {
  count        = local.use_tgw ? 1 : 0
  gateway      = var.tgw_id
  name         = "${var.prefix}-vpc"
  network_type = "vpc"
  network_id   = ibm_is_vpc.vpc.crn
}
