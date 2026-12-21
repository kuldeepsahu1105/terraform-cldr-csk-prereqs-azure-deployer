variable "prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "create_vnet" {
  type = bool
}

variable "vnet_name" {
  type = string
}

variable "existing_vnet_name" {
  type = string
}

variable "existing_vnet_resource_group_name" {
  type = string
}

variable "vnet_address_space" {
  type = list(string)
}

variable "private_subnets" {
  type = map(object({
    name              = optional(string, "")
    address_prefixes  = optional(list(string), [])
    existing_id       = optional(string, "")
    service_endpoints = optional(list(string), [])
    delegations = optional(list(object({
      name    = string
      service = string
      actions = optional(list(string), [])
    })), [])
  }))
}

variable "public_subnets" {
  type = map(object({
    name             = optional(string, "")
    address_prefixes = optional(list(string), [])
    existing_id      = optional(string, "")
  }))
}

variable "enable_nat_gateway" {
  type = bool
}

variable "nat_gateway_idle_timeout" {
  type = number
}

variable "manage_nsg_associations" {
  type = bool
}

variable "retain_public_nsg_associations" {
  type    = bool
  default = false
}

variable "private_inbound_rules" {
  type = list(object({
    name                       = string
    priority                   = number
    access                     = optional(string, "Allow")
    protocol                   = optional(string, "*")
    source_port_range          = optional(string, "*")
    destination_port_ranges    = list(string)
    source_address_prefixes    = list(string)
    destination_address_prefix = optional(string, "*")
  }))
}

variable "create_azure_bastion_subnet" {
  type = bool
}

variable "azure_bastion_subnet_cidr" {
  type = string
}

variable "admin_source_cidrs" {
  type = list(string)

  validation {
    condition = alltrue([
      for cidr in var.admin_source_cidrs :
      can(cidrhost(cidr, 0)) && try(tonumber(split("/", cidr)[1]) > 0, false)
    ])
    error_message = "admin_source_cidrs must contain valid IPv4 or IPv6 CIDRs with prefix lengths greater than zero."
  }
}

variable "bastion_enable_http" {
  type    = bool
  default = false
}

variable "bastion_http01_enabled" {
  type    = bool
  default = false
}

variable "admin_http_asg_id" {
  type    = string
  default = null
}

variable "public_ingress_cidrs" {
  type    = list(string)
  default = []
}

variable "tags" {
  type = map(string)
}
