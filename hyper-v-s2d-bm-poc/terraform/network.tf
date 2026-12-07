data "ibm_resource_group" "rg" {
  name = var.resource_group
}

data "ibm_is_images" "stock" {
  visibility = "public"
  status     = "available"
}

resource "ibm_is_vpc" "vpc" {
  name                      = "${var.prefix}-vpc"
  resource_group            = data.ibm_resource_group.rg.id
  address_prefix_management = "manual"
}

# <prefix>-sg goes on the hosts and VSIs; <prefix>-vm-sg on the VLAN
# interfaces of VMs. Both allow the private range in and everything out.
resource "ibm_is_security_group" "sg" {
  for_each       = { host = "${var.prefix}-sg", vm = "${var.prefix}-vm-sg" }
  name           = each.value
  vpc            = ibm_is_vpc.vpc.id
  resource_group = data.ibm_resource_group.rg.id
}

resource "ibm_is_security_group_rule" "rule" {
  for_each = {
    for pair in setproduct(["host", "vm"], ["inbound", "outbound"]) :
    "${pair[0]}-${pair[1]}" => { group = pair[0], direction = pair[1] }
  }
  group     = ibm_is_security_group.sg[each.value.group].id
  direction = each.value.direction
  remote    = each.value.direction == "inbound" ? "10.0.0.0/8" : "0.0.0.0/0"
}

resource "ibm_is_ssh_key" "key" {
  name           = "${var.prefix}-key"
  public_key     = trimspace(var.ssh_public_key)
  type           = startswith(trimspace(var.ssh_public_key), "ssh-ed25519") ? "ed25519" : "rsa"
  resource_group = data.ibm_resource_group.rg.id
}

resource "ibm_is_vpc_address_prefix" "zone" {
  for_each = local.zone_cidr
  name     = "${var.prefix}-prefix-${each.key}"
  vpc      = ibm_is_vpc.vpc.id
  zone     = each.key
  cidr     = each.value
}

resource "ibm_is_public_gateway" "zone" {
  for_each       = local.zone_cidr
  name           = "${var.prefix}-pgw-${each.key}"
  vpc            = ibm_is_vpc.vpc.id
  zone           = each.key
  resource_group = data.ibm_resource_group.rg.id
}

resource "ibm_is_subnet" "zone" {
  for_each        = local.zone_cidr
  name            = "${var.prefix}-subnet-${each.key}"
  vpc             = ibm_is_vpc.vpc.id
  zone            = each.key
  ipv4_cidr_block = each.value
  public_gateway  = ibm_is_public_gateway.zone[each.key].id
  resource_group  = data.ibm_resource_group.rg.id

  depends_on = [ibm_is_vpc_address_prefix.zone]
}

# The management subnet holds the domain controller and the witness. It holds
# no cluster IP.
resource "ibm_is_vpc_address_prefix" "mgmt" {
  count = local.mgmt_requested ? 1 : 0
  name  = "${var.prefix}-prefix-mgmt"
  vpc   = ibm_is_vpc.vpc.id
  zone  = local.mgmt_zone
  cidr  = var.mgmt_cidr
}

resource "ibm_is_public_gateway" "mgmt" {
  count          = local.mgmt_own_pgw ? 1 : 0
  name           = "${var.prefix}-pgw-mgmt-${local.mgmt_zone}"
  vpc            = ibm_is_vpc.vpc.id
  zone           = local.mgmt_zone
  resource_group = data.ibm_resource_group.rg.id
}

resource "ibm_is_subnet" "mgmt" {
  count           = local.mgmt_requested ? 1 : 0
  name            = "${var.prefix}-subnet-mgmt"
  vpc             = ibm_is_vpc.vpc.id
  zone            = local.mgmt_zone
  ipv4_cidr_block = var.mgmt_cidr
  public_gateway  = local.mgmt_own_pgw ? ibm_is_public_gateway.mgmt[0].id : ibm_is_public_gateway.zone[local.mgmt_zone].id
  resource_group  = data.ibm_resource_group.rg.id

  depends_on = [ibm_is_vpc_address_prefix.mgmt]
}

# One reserved cluster IP per subnet that holds a node.
resource "ibm_is_subnet_reserved_ip" "cluster" {
  for_each = local.cluster_ip
  subnet   = ibm_is_subnet.zone[each.key].id
  address  = each.value
  name     = "${var.prefix}-cluster-ip-${local.zone_number[each.key]}"
}
