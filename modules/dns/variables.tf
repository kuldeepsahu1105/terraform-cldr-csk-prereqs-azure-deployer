variable "prefix" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "vnet_id" {
  type = string
}

variable "create_private_zones" {
  type = bool
}

variable "private_zone_names" {
  type = set(string)
}

variable "create_public_zone" {
  type = bool
}

variable "public_zone_name" {
  type = string
}

variable "create_parent_delegation" {
  type = bool
}

variable "parent_zone_name" {
  type = string
}

variable "parent_zone_resource_group_name" {
  type = string
}

variable "delegation_record_name" {
  type = string
}

variable "tags" {
  type = map(string)
}
