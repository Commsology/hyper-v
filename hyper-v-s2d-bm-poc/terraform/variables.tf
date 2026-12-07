variable "prefix" {
  description = "Name prefix for every resource."
  type        = string
  default     = "poc-s2d-bm"
}

variable "region" {
  description = "IBM Cloud region."
  type        = string
  default     = "eu-de"
}

variable "resource_group" {
  description = "Name of an existing resource group."
  type        = string
  default     = "poc-s2d-bm-rg"
}

variable "zones" {
  description = "Every zone of the region that gets the cluster IP routes in the default routing table."
  type        = list(string)
  default     = ["eu-de-1", "eu-de-2", "eu-de-3"]
}

variable "node_zones" {
  description = "Zone of node 1 and of node 2, in that order. One subnet, public gateway and cluster IP is created per distinct zone."
  type        = list(string)
  default     = ["eu-de-1", "eu-de-2"]

  validation {
    condition     = length(var.node_zones) == 2
    error_message = "node_zones needs exactly two zones, one for each node."
  }
}

variable "node_profile" {
  description = "Bare metal profile for both nodes."
  type        = string
  default     = "bx3d-metal-48x256"
}

variable "dc_profile" {
  description = "Profile of the domain controller VSI."
  type        = string
  default     = "bx2-4x16"
}

variable "witness_profile" {
  description = "Profile of the file share witness VSI."
  type        = string
  default     = "bx2-2x8"
}

variable "node_image_prefix" {
  description = "Name prefix of the stock bare metal image. The newest available image with this prefix is used."
  type        = string
  default     = "ibm-windows-server-2025-full-datacenter-amd64-"
}

variable "dc_image_prefix" {
  description = "Name prefix of the stock image for the VSIs. The newest available image with this prefix is used."
  type        = string
  default     = "ibm-windows-server-2025-full-standard-amd64-"
}

variable "node_image_id" {
  description = "Image ID for the nodes. When null, the newest image matching node_image_prefix is used."
  type        = string
  default     = null
}

variable "dc_image_id" {
  description = "Image ID for the VSIs. When null, the newest image matching dc_image_prefix is used."
  type        = string
  default     = null
}

variable "win_admin_password" {
  description = "Windows Administrator password, set by the user data."
  type        = string
  sensitive   = true
}

variable "ssh_public_key" {
  description = "Contents of the SSH public key, registered as <prefix>-key."
  type        = string
}

variable "allowed_vlans" {
  description = "VLAN IDs allowed on both nodes' PCI interfaces: 100 for VM VLAN interfaces, 201 and 202 for the SDN provider network."
  type        = list(number)
  default     = [100, 201, 202]
}

variable "mgmt_zone" {
  description = "Empty for no management subnet (the domain controller then sits in node 1's subnet), auto for the first zone that holds no node, or a zone name."
  type        = string
  default     = ""

  validation {
    condition     = var.mgmt_zone == "" || var.mgmt_zone == "auto" || can(regex("^[a-z]+-[a-z]+-[1-3]$", var.mgmt_zone))
    error_message = "mgmt_zone must be empty, auto or a zone name such as eu-de-3."
  }
}

variable "mgmt_cidr" {
  description = "CIDR of the management subnet."
  type        = string
  default     = "10.10.20.0/24"
}

variable "witness_vsi" {
  description = "Create the file share witness VSI in the management subnet (implies mgmt_zone = auto when mgmt_zone is empty)."
  type        = bool
  default     = false
}

variable "tgw_id" {
  description = "ID of a transit gateway to connect the VPC to. Empty for none. A value also creates the transit gateway ingress routing table."
  type        = string
  default     = ""
}

variable "userdata_template" {
  description = "Path of the user data template."
  type        = string
  default     = null
}
