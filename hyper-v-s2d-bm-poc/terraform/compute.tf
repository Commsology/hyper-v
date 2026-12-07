resource "ibm_is_bare_metal_server" "node" {
  count          = 2
  name           = format("%s-node-%02d", var.prefix, count.index + 1)
  zone           = var.node_zones[count.index]
  profile        = var.node_profile
  image          = local.node_image_id
  keys           = [ibm_is_ssh_key.key.id]
  user_data      = local.user_data
  resource_group = data.ibm_resource_group.rg.id

  metadata_service {
    enabled = true
  }

  # The security group is set at create time; it cannot be added later.
  # Allowed VLANs and IP spoofing let the node carry VM VLAN interfaces and
  # answer for the cluster IPs.
  primary_network_interface {
    subnet            = ibm_is_subnet.zone[var.node_zones[count.index]].id
    security_groups   = [ibm_is_security_group.sg["host"].id]
    allowed_vlans     = var.allowed_vlans
    allow_ip_spoofing = true
  }

  lifecycle {
    precondition {
      condition     = local.node_image_id != "none"
      error_message = "No available image named ${var.node_image_prefix}*. Set node_image_id."
    }
  }
}

# The server resource does not return the interface address; read it back.
data "ibm_is_bare_metal_server" "node" {
  count      = 2
  identifier = ibm_is_bare_metal_server.node[count.index].id
}

resource "ibm_is_instance" "dc" {
  name           = "${var.prefix}-dc-01"
  vpc            = ibm_is_vpc.vpc.id
  zone           = local.dc_zone
  profile        = var.dc_profile
  image          = local.dc_image_id
  keys           = [ibm_is_ssh_key.key.id]
  user_data      = local.user_data
  resource_group = data.ibm_resource_group.rg.id

  metadata_service {
    enabled = true
  }

  primary_network_interface {
    subnet          = local.dc_subnet_id
    security_groups = [ibm_is_security_group.sg["host"].id]
  }

  lifecycle {
    precondition {
      condition     = local.dc_image_id != "none"
      error_message = "No available image named ${var.dc_image_prefix}*. Set dc_image_id."
    }
  }
}

resource "ibm_is_instance" "witness" {
  count          = var.witness_vsi ? 1 : 0
  name           = "${var.prefix}-witness-01"
  vpc            = ibm_is_vpc.vpc.id
  zone           = local.dc_zone
  profile        = var.witness_profile
  image          = local.dc_image_id
  keys           = [ibm_is_ssh_key.key.id]
  user_data      = local.user_data
  resource_group = data.ibm_resource_group.rg.id

  metadata_service {
    enabled = true
  }

  primary_network_interface {
    subnet          = local.dc_subnet_id
    security_groups = [ibm_is_security_group.sg["host"].id]
  }
}
