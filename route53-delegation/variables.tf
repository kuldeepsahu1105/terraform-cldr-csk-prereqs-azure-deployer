variable "aws_region" {
  type        = string
  description = "AWS provider region, explicitly selected by the operator."
}

variable "aws_account_id" {
  type        = string
  description = "Expected AWS account ID; the provider rejects other accounts."
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit AWS account ID."
  }
}

variable "parent_zone_id" {
  type        = string
  description = "ID of the existing public Route 53 parent hosted zone."
  validation {
    condition     = can(regex("^Z[A-Z0-9]+$", var.parent_zone_id))
    error_message = "parent_zone_id must be a Route 53 hosted zone ID."
  }
}

variable "child_zone_name" {
  type        = string
  description = "Exact Azure public DNS zone name from the Azure prerequisites output."
  validation {
    condition     = length(var.child_zone_name) <= 253 && can(regex("(?i)^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}\\.?$", var.child_zone_name))
    error_message = "child_zone_name must be a valid DNS name."
  }
}

variable "child_name_servers" {
  type        = set(string)
  description = "Azure authoritative name servers from public_dns_name_servers."
  validation {
    condition = length(var.child_name_servers) > 0 && alltrue([
      for name in var.child_name_servers : can(regex("(?i)^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}\\.?$", name))
    ])
    error_message = "child_name_servers must contain valid authoritative DNS names."
  }
}
