variable "prefix" {
  type = string
}

variable "create_identity" {
  type = bool
}

variable "display_name" {
  type = string
}

variable "owner_object_ids" {
  type = set(string)
}

variable "role_names" {
  type = set(string)
}

variable "role_scope" {
  type = string
}

variable "create_client_secret" {
  type = bool
}

variable "client_secret_display_name" {
  type = string
}

variable "secret_end_date_relative" {
  type = string
}

variable "graph_propagation_delay" {
  type = string
}
