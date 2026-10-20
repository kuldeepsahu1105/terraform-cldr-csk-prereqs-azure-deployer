variable "enabled" {
  type = bool
}

variable "mode" {
  type = string
}

variable "ccf_base_url" {
  type = string
}

variable "ccf_domain" {
  type = string
}

variable "robot_access_key" {
  type      = string
  sensitive = true
}

variable "robot_secret_key" {
  type      = string
  sensitive = true
}

variable "cloud_credential_name" {
  type = string
}

variable "azure_client_id" {
  type = string
}

variable "azure_client_secret" {
  type      = string
  sensitive = true
  nullable  = true
}

variable "azure_tenant_id" {
  type = string
}

variable "azure_subscription_id" {
  type = string
}

variable "registration_path" {
  type = string
}

variable "registration_method" {
  type = string
}

variable "registration_headers_json" {
  type      = string
  sensitive = true
}

variable "registration_payload_json" {
  type      = string
  sensitive = true
}
