variable "prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "create_azure_bastion" {
  type = bool
}

variable "bastion_subnet_id" {
  type     = string
  nullable = true
}

variable "create_admin_vm" {
  type = bool
}

variable "bootstrap_admin_vm" {
  type = bool
}

variable "install_admin_vm_dns_toolkit" {
  type = bool
}

variable "admin_vm_subnet_id" {
  type = string
}

variable "admin_vm_size" {
  type = string
}

variable "admin_username" {
  type = string
}

variable "admin_ssh_public_key" {
  type = string
}

variable "create_admin_public_ip" {
  type = bool
}

variable "tags" {
  type = map(string)
}
