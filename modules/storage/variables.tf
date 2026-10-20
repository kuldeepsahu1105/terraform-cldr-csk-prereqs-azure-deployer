variable "prefix" {
  type = string
}

variable "location" {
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

variable "allowed_subnet_ids" {
  type = list(string)
}

variable "tags" {
  type = map(string)
}
