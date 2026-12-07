output "vpc_id" {
  value = ibm_is_vpc.vpc.id
}

output "node_names" {
  value = ibm_is_bare_metal_server.node[*].name
}

output "node_ips" {
  value = local.node_ip
}

output "node_zones" {
  value = var.node_zones
}

output "dc_ip" {
  value = try(ibm_is_instance.dc.primary_network_interface[0].primary_ip[0].address, null)
}

output "witness_ip" {
  value = var.witness_vsi ? try(ibm_is_instance.witness[0].primary_network_interface[0].primary_ip[0].address, null) : null
}

output "cluster_ips" {
  value = values(local.cluster_ip)
}

output "management_subnet_id" {
  value = local.mgmt_requested ? ibm_is_subnet.mgmt[0].id : null
}
