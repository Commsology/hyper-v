# Plan-level checks with a mocked IBM provider: no credentials, no cost.
# They fix what the default two-node plan and the full plan must contain.

mock_provider "ibm" {}

override_data {
  target = data.ibm_resource_group.rg
  values = { id = "rg-id" }
}

override_data {
  target = data.ibm_is_images.stock
  values = {
    images = [
      { id = "img-node-4", name = "ibm-windows-server-2025-full-datacenter-amd64-4", status = "available" },
      { id = "img-node-10", name = "ibm-windows-server-2025-full-datacenter-amd64-10", status = "available" },
      { id = "img-node-11-dep", name = "ibm-windows-server-2025-full-datacenter-amd64-11", status = "deprecated" },
      { id = "img-dc-7", name = "ibm-windows-server-2025-full-standard-amd64-7", status = "available" },
    ]
  }
}

override_data {
  target = data.ibm_is_bare_metal_server.node
  values = {
    primary_network_interface = [{ primary_ip = [{ address = "10.10.0.4" }] }]
  }
}

variables {
  resource_group     = "poc-s2d-bm-rg"
  win_admin_password = "Test-Password-1!"
  ssh_public_key     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest test@example"
}

run "default_two_node_plan" {
  command = plan

  assert {
    condition     = ibm_is_vpc.vpc.name == "poc-s2d-bm-vpc" && ibm_is_vpc.vpc.address_prefix_management == "manual"
    error_message = "VPC must be <prefix>-vpc with manual address prefix management"
  }
  assert {
    condition     = length(ibm_is_security_group.sg) == 2 && ibm_is_security_group.sg["host"].name == "poc-s2d-bm-sg" && ibm_is_security_group.sg["vm"].name == "poc-s2d-bm-vm-sg"
    error_message = "two security groups <prefix>-sg and <prefix>-vm-sg"
  }
  assert {
    condition     = length(ibm_is_security_group_rule.rule) == 4
    error_message = "each security group has one inbound and one outbound rule"
  }
  assert {
    condition     = ibm_is_security_group_rule.rule["host-inbound"].remote == "10.0.0.0/8" && ibm_is_security_group_rule.rule["host-outbound"].remote == "0.0.0.0/0"
    error_message = "inbound all from 10.0.0.0/8, outbound all to 0.0.0.0/0"
  }
  assert {
    condition     = ibm_is_ssh_key.key.name == "poc-s2d-bm-key" && ibm_is_ssh_key.key.type == "ed25519"
    error_message = "SSH key <prefix>-key, with its type taken from the public key"
  }
  assert {
    condition     = length(ibm_is_vpc_address_prefix.zone) == 2 && length(ibm_is_public_gateway.zone) == 2 && length(ibm_is_subnet.zone) == 2
    error_message = "one address prefix, public gateway and subnet per node zone"
  }
  assert {
    condition     = ibm_is_subnet.zone["eu-de-2"].ipv4_cidr_block == "10.10.1.0/24" && ibm_is_subnet.zone["eu-de-2"].name == "poc-s2d-bm-subnet-eu-de-2"
    error_message = "zone N subnet is 10.10.(N-1).0/24 named <prefix>-subnet-<zone>"
  }
  assert {
    condition     = length(ibm_is_vpc_address_prefix.mgmt) == 0 && length(ibm_is_subnet.mgmt) == 0 && length(ibm_is_instance.witness) == 0
    error_message = "no management subnet or witness by default"
  }
  assert {
    condition     = length(ibm_is_bare_metal_server.node) == 2
    error_message = "two bare metal nodes"
  }
  assert {
    condition     = ibm_is_bare_metal_server.node[0].name == "poc-s2d-bm-node-01" && ibm_is_bare_metal_server.node[0].profile == "bx3d-metal-48x256" && ibm_is_bare_metal_server.node[0].image == "img-node-10"
    error_message = "node name, profile and newest available stock Datacenter image"
  }
  assert {
    condition     = ibm_is_bare_metal_server.node[0].metadata_service[0].enabled == true && ibm_is_bare_metal_server.node[0].primary_network_interface[0].allow_ip_spoofing == true && length(ibm_is_bare_metal_server.node[0].primary_network_interface[0].allowed_vlans) == 3
    error_message = "metadata service on, IP spoofing on, three allowed VLANs"
  }
  assert {
    condition     = length(regexall("__[A-Z_]+__", ibm_is_bare_metal_server.node[0].user_data)) == 0 && length(regexall("\r\n", ibm_is_bare_metal_server.node[0].user_data)) > 20
    error_message = "user data has no unreplaced placeholder and uses CRLF line endings"
  }
  assert {
    condition     = ibm_is_instance.dc.name == "poc-s2d-bm-dc-01" && ibm_is_instance.dc.profile == "bx2-4x16" && ibm_is_instance.dc.image == "img-dc-7"
    error_message = "one domain controller VSI on the stock Standard image"
  }
  assert {
    condition     = length(ibm_is_subnet_reserved_ip.cluster) == 2 && ibm_is_subnet_reserved_ip.cluster["eu-de-1"].address == "10.10.0.50" && ibm_is_subnet_reserved_ip.cluster["eu-de-2"].address == "10.10.1.50"
    error_message = "one cluster IP per node zone"
  }
  assert {
    condition     = length(ibm_is_vpc_routing_table_route.default) == 6 && ibm_is_vpc_routing_table_route.default["eu-de-1/eu-de-3"].destination == "10.10.0.50/32"
    error_message = "a /32 route per cluster IP in every zone of the default table: 2 IPs x 3 zones"
  }
  assert {
    condition     = length(ibm_is_vpc_routing_table.tgw_ingress) == 0 && length(ibm_is_vpc_routing_table_route.ingress) == 0 && length(ibm_tg_connection.vpc) == 0
    error_message = "no transit gateway objects without tgw_id"
  }
}

run "full_plan_with_mgmt_witness_and_tgw" {
  command = plan

  variables {
    mgmt_zone   = "auto"
    witness_vsi = true
    tgw_id      = "tgw-1234"
  }

  assert {
    condition     = length(ibm_is_vpc_address_prefix.mgmt) == 1 && ibm_is_vpc_address_prefix.mgmt[0].zone == "eu-de-3" && ibm_is_vpc_address_prefix.mgmt[0].cidr == "10.10.20.0/24"
    error_message = "auto picks the first zone without a node"
  }
  assert {
    condition     = length(ibm_is_public_gateway.mgmt) == 1 && length(ibm_is_subnet.mgmt) == 1 && ibm_is_subnet.mgmt[0].name == "poc-s2d-bm-subnet-mgmt"
    error_message = "management public gateway and subnet"
  }
  assert {
    condition     = length(ibm_is_instance.witness) == 1 && ibm_is_instance.witness[0].name == "poc-s2d-bm-witness-01" && ibm_is_instance.witness[0].profile == "bx2-2x8"
    error_message = "witness VSI"
  }
  assert {
    condition     = length(ibm_is_vpc_routing_table.tgw_ingress) == 1 && ibm_is_vpc_routing_table.tgw_ingress[0].route_transit_gateway_ingress == true
    error_message = "transit gateway ingress routing table"
  }
  assert {
    condition     = length(ibm_is_vpc_routing_table_route.ingress) == 2 && length(ibm_is_vpc_routing_table_route.default) == 6
    error_message = "one ingress route per cluster IP plus the six default-table routes"
  }
  assert {
    condition     = length(ibm_tg_connection.vpc) == 1 && ibm_tg_connection.vpc[0].network_type == "vpc" && ibm_tg_connection.vpc[0].name == "poc-s2d-bm-vpc"
    error_message = "transit gateway connection named <prefix>-vpc"
  }
}

run "both_nodes_in_one_zone" {
  command = plan

  variables {
    node_zones = ["eu-de-1", "eu-de-1"]
  }

  assert {
    condition     = length(ibm_is_subnet.zone) == 1 && length(ibm_is_subnet_reserved_ip.cluster) == 1 && length(ibm_is_vpc_routing_table_route.default) == 3
    error_message = "one subnet, one cluster IP and three routes when both nodes share a zone"
  }
}
