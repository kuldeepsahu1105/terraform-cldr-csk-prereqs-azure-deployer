variable "prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "nfs_location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "subscription_id" {
  type = string
}

variable "create_storage_account" {
  type = bool
}

variable "storage_account_name" {
  type = string
}

variable "create_blob_container" {
  type = bool
}

variable "blob_container_name" {
  type = string
}

variable "create_file_share" {
  type = bool
}

variable "file_share_name" {
  type = string
}

variable "file_share_quota_gb" {
  type = number
}

variable "create_nfs_file_share" {
  type = bool
}

variable "nfs_storage_account_name" {
  type = string
}

variable "nfs_file_share_name" {
  type = string
}

variable "nfs_file_share_quota_gb" {
  type = number
}

variable "nfs_private_endpoint_subnet_id" {
  type = string
}

variable "nfs_private_dns_zone_id" {
  type = string
}

variable "vnet_id" {
  type = string
}

variable "allowed_subnet_ids" {
  type = list(string)
}

variable "tags" {
  type = map(string)
}
