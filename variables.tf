## =============================================================================
## DEPLOYMENT IDENTITY AND AZURE AUTHENTICATION
## =============================================================================

variable "prefix" {
  type        = string
  description = "Required deployment identity. Update once per environment; it derives default resource names and artifact filenames."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,14}[a-z0-9]$", var.prefix))
    error_message = "prefix must be 4-16 lowercase alphanumeric/hyphen characters, start with a letter, and end with an alphanumeric character."
  }
}

variable "location" {
  type        = string
  description = "Required Azure region used for created resources."
  default     = "eastus"
}

variable "owner" {
  type        = string
  description = "Optional owner tag. Update to identify the team responsible for managed resources."
  default     = "platform-team"
}

variable "tags" {
  type        = map(string)
  description = "Optional additional tags applied to managed resources."
  default     = {}
}

variable "azure_authentication_mode" {
  type        = string
  description = "Choose exactly one provider authentication mode: azure_cli uses the active az login; service_principal uses explicit variables or ARM_* environment variables."
  default     = "azure_cli"

  validation {
    condition     = contains(["azure_cli", "service_principal"], var.azure_authentication_mode)
    error_message = "azure_authentication_mode must be azure_cli or service_principal."
  }
}

variable "azure_subscription_id" {
  type        = string
  description = "Optional Azure subscription UUID. Prefer ARM_SUBSCRIPTION_ID; otherwise set a real UUID. Use literal null, never an empty string, to omit it."
  default     = null
  nullable    = true

  validation {
    condition = (
      var.azure_subscription_id == null ||
      (
        can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id)) &&
        var.azure_subscription_id != "00000000-0000-0000-0000-000000000000"
      )
    )
    error_message = "azure_subscription_id must be null or a non-zero UUID. Remove sample 00000000 placeholders so ARM_SUBSCRIPTION_ID/provider discovery can be used."
  }
}

variable "azure_tenant_id" {
  type        = string
  description = "Optional Microsoft Entra tenant UUID. Azure CLI can discover it and service-principal mode can use ARM_TENANT_ID. Use literal null, never an empty string, to omit it."
  default     = null
  nullable    = true

  validation {
    condition = (
      var.azure_tenant_id == null ||
      (
        can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_tenant_id)) &&
        var.azure_tenant_id != "00000000-0000-0000-0000-000000000000"
      )
    )
    error_message = "azure_tenant_id must be null or a non-zero UUID. Remove sample 00000000 placeholders so Azure CLI/provider discovery can be used."
  }
}

variable "azure_client_id" {
  type        = string
  description = "Optional deployment service-principal client UUID. Not used in azure_cli mode; prefer ARM_CLIENT_ID in service-principal mode. Use literal null, never an empty string, to omit it."
  default     = null
  nullable    = true

  validation {
    condition = (
      var.azure_client_id == null ||
      (
        can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_client_id)) &&
        var.azure_client_id != "00000000-0000-0000-0000-000000000000"
      )
    )
    error_message = "azure_client_id must be null or a non-zero UUID. It is not needed in azure_cli mode."
  }
}

variable "azure_client_secret" {
  type        = string
  description = "Optional deployment service-principal credential. Not used in azure_cli mode; prefer ARM_CLIENT_SECRET and keep this literal null rather than using an empty string or storing a secret in tfvars."
  sensitive   = true
  default     = null
  nullable    = true
}

## =============================================================================
## RESOURCE GROUP AND NETWORK
## =============================================================================

variable "create_resource_group" {
  type        = bool
  description = "Keep true to create a resource group. Set false only to reuse resource_group_name."
  default     = true
}

variable "resource_group_name" {
  type        = string
  description = "Create/reuse setting. Empty derives <prefix>-csk-prereqs-rg when creating; a real existing name is required when create_resource_group=false."
  default     = ""

  validation {
    condition     = var.create_resource_group || length(trimspace(var.resource_group_name)) > 0
    error_message = "resource_group_name is required when create_resource_group is false."
  }
}

variable "create_vnet" {
  type        = bool
  description = "Keep true to create a VNet. Set false only to reuse existing_vnet_name."
  default     = true
}

variable "vnet_name" {
  type        = string
  description = "Optional created VNet name override. Leave empty to use <prefix>-csk-vnet; ignored when reusing a VNet."
  default     = ""
}

variable "existing_vnet_name" {
  type        = string
  description = "Conditional. Required when create_vnet=false; leave empty when creating the VNet."
  default     = ""

  validation {
    condition     = var.create_vnet || length(trimspace(var.existing_vnet_name)) > 0
    error_message = "existing_vnet_name is required when create_vnet is false."
  }
}

variable "existing_vnet_resource_group_name" {
  type        = string
  description = "Conditional existing-VNet resource group override. Leave empty to use resource_group_name."
  default     = ""
}

variable "vnet_address_space" {
  type        = list(string)
  description = "Review before apply. Address spaces used only for a created VNet."
  default     = ["10.42.0.0/16"]

  validation {
    condition     = length(var.vnet_address_space) > 0 && alltrue([for cidr in var.vnet_address_space : can(cidrhost(cidr, 0))])
    error_message = "vnet_address_space must contain valid CIDR blocks."
  }
}

variable "private_subnets" {
  type = map(object({
    name             = optional(string, "")
    address_prefixes = optional(list(string), [])
    existing_id      = optional(string, "")
    service_endpoints = optional(list(string), [
      "Microsoft.Storage"
    ])
    delegations = optional(list(object({
      name    = string
      service = string
      actions = optional(list(string), [])
    })), [])
  }))
  description = "Review before apply. For each private subnet choose exactly one mode: set address_prefixes to create it, or existing_id to reuse it."
  default = {
    private-1 = {
      address_prefixes = ["10.42.1.0/24"]
    }
    private-2 = {
      address_prefixes = ["10.42.2.0/24"]
    }
  }

  validation {
    condition = length(var.private_subnets) > 0 && alltrue([
      for key, subnet in var.private_subnets :
      (length(subnet.address_prefixes) > 0) != (length(trimspace(subnet.existing_id)) > 0) &&
      alltrue([for cidr in subnet.address_prefixes : can(cidrhost(cidr, 0))]) &&
      (
        subnet.existing_id != "" ||
        can(regex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$", subnet.name != "" ? subnet.name : "${var.prefix}-${key}-snet"))
      )
    ])
    error_message = "Each private subnet must set exactly one of address_prefixes or existing_id, and its explicit or prefix-derived name must be a valid Azure subnet name."
  }
}

variable "public_subnets" {
  type = map(object({
    name             = optional(string, "")
    address_prefixes = optional(list(string), [])
    existing_id      = optional(string, "")
  }))
  description = "Optional public subnets. For each entry choose exactly one mode: set address_prefixes to create it, or existing_id to reuse it."
  default     = {}

  validation {
    condition = alltrue([
      for key, subnet in var.public_subnets :
      (length(subnet.address_prefixes) > 0) != (length(trimspace(subnet.existing_id)) > 0) &&
      alltrue([for cidr in subnet.address_prefixes : can(cidrhost(cidr, 0))]) &&
      (
        subnet.existing_id != "" ||
        can(regex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$", subnet.name != "" ? subnet.name : "${var.prefix}-${key}-snet"))
      )
    ])
    error_message = "Each public subnet must set exactly one of address_prefixes or existing_id, and its explicit or prefix-derived name must be a valid Azure subnet name."
  }
}

variable "enable_nat_gateway" {
  type        = bool
  description = "Optional managed private egress. Keep false for no NAT Gateway; set true to create one and attach it to all managed private subnets."
  default     = false
}

variable "nat_gateway_idle_timeout_minutes" {
  type        = number
  description = "Optional NAT Gateway TCP idle timeout. Update only when enable_nat_gateway=true and workload requirements differ from the default."
  default     = 10

  validation {
    condition     = var.nat_gateway_idle_timeout_minutes >= 4 && var.nat_gateway_idle_timeout_minutes <= 120
    error_message = "nat_gateway_idle_timeout_minutes must be between 4 and 120."
  }
}

variable "manage_subnet_nsg_associations" {
  type        = bool
  description = "Keep true to associate module-created NSGs with configured created and reused subnets. Set false only when associations are managed externally."
  default     = true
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
  description = "Optional explicit inbound rules for the private subnet NSG. Leave [] to add none; populate only with approved ports and source CIDRs."
  default     = []

  validation {
    condition = (
      length(distinct([for rule in var.private_inbound_rules : rule.priority])) == length(var.private_inbound_rules) &&
      alltrue([
        for rule in var.private_inbound_rules :
        rule.priority >= 100 && rule.priority <= 4096 &&
        length(rule.destination_port_ranges) > 0 &&
        length(rule.source_address_prefixes) > 0
      ])
    )
    error_message = "Private NSG priorities must be unique and between 100-4096; port and source lists must not be empty."
  }
}

## =============================================================================
## OPTIONAL ADMINISTRATIVE ACCESS
## =============================================================================

variable "create_azure_bastion" {
  type        = bool
  description = "Keep false for no Azure Bastion. Set true to create Bastion and its required AzureBastionSubnet."
  default     = false
}

variable "azure_bastion_subnet_cidr" {
  type        = string
  description = "Conditional AzureBastionSubnet CIDR. Review when create_azure_bastion=true; Azure requires /26 or larger."
  default     = "10.42.250.0/26"

  validation {
    condition = (
      can(cidrhost(var.azure_bastion_subnet_cidr, 0)) &&
      can(tonumber(split("/", var.azure_bastion_subnet_cidr)[1])) &&
      tonumber(split("/", var.azure_bastion_subnet_cidr)[1]) <= 26
    )
    error_message = "azure_bastion_subnet_cidr must be a valid IPv4 CIDR with a /26 or larger address range."
  }
}

variable "create_admin_vm" {
  type        = bool
  description = "Keep false for no admin VM. Set true to create an Ubuntu VM in admin_vm_subnet_key and provide admin_ssh_public_key."
  default     = false
}

variable "admin_vm_subnet_key" {
  type        = string
  description = "Conditional subnet key from private_subnets or public_subnets, used only when create_admin_vm=true."
  default     = "private-1"

  validation {
    condition     = !var.create_admin_vm || contains(keys(merge(var.private_subnets, var.public_subnets)), var.admin_vm_subnet_key)
    error_message = "admin_vm_subnet_key must reference a configured private_subnets or public_subnets key."
  }
}

variable "admin_vm_size" {
  type        = string
  description = "Azure VM SKU for the admin VM."
  default     = "Standard_D2s_v5"
}

variable "admin_username" {
  type        = string
  description = "Admin VM login name."
  default     = "cskadmin"
}

variable "admin_ssh_public_key" {
  type        = string
  description = "Conditional existing OpenSSH public key. Required when create_admin_vm=true; never place a private key here."
  default     = ""

  validation {
    condition     = !var.create_admin_vm || can(regex("^ssh-(rsa|ed25519|ecdsa-[^ ]+) ", trimspace(var.admin_ssh_public_key)))
    error_message = "admin_ssh_public_key must be a valid OpenSSH public key when create_admin_vm is true."
  }
}

variable "admin_vm_public_ip" {
  type        = bool
  description = "Security choice. Keep false to prefer Azure Bastion/private connectivity. Set true only with restricted admin_source_cidrs."
  default     = false
}

variable "admin_source_cidrs" {
  type        = list(string)
  description = "Conditional trusted CIDRs allowed to SSH to an admin VM. Required and non-empty when admin_vm_public_ip=true."
  default     = []

  validation {
    condition = (
      (!var.admin_vm_public_ip || length(var.admin_source_cidrs) > 0) &&
      alltrue([for cidr in var.admin_source_cidrs : can(cidrhost(cidr, 0))])
    )
    error_message = "admin_source_cidrs must contain valid CIDRs and must not be empty when admin_vm_public_ip is true."
  }
}

## =============================================================================
## OPTIONAL STORAGE
## =============================================================================

variable "create_storage_account" {
  type        = bool
  description = "Keep false for no storage. Set true to create an encrypted StorageV2 account for downstream CCF/AWC artifacts."
  default     = false
}

variable "storage_account_name" {
  type        = string
  description = "Optional globally unique storage account name. Leave empty to derive a deterministic name from prefix and subscription."
  default     = ""

  validation {
    condition     = var.storage_account_name == "" || can(regex("^[a-z0-9]{3,24}$", var.storage_account_name))
    error_message = "storage_account_name must be 3-24 lowercase alphanumeric characters."
  }
}

variable "create_blob_container" {
  type        = bool
  description = "Conditional storage choice. Keep true to create a private blob container when create_storage_account=true."
  default     = true
}

variable "blob_container_name" {
  type        = string
  description = "Blob container name. Empty derives <prefix>-ccf-artifacts."
  default     = ""

  validation {
    condition     = var.blob_container_name == "" || can(regex("^[a-z0-9](?:[a-z0-9-]{1,61}[a-z0-9])$", var.blob_container_name))
    error_message = "blob_container_name must be empty or a valid 3-63 character lowercase Azure container name."
  }
}

variable "create_file_share" {
  type        = bool
  description = "Conditional storage choice. Keep false for no Azure Files share; set true only when create_storage_account=true and a share is required."
  default     = false
}

variable "file_share_quota_gb" {
  type        = number
  description = "Azure Files share quota in GiB."
  default     = 100

  validation {
    condition     = var.file_share_quota_gb >= 1 && var.file_share_quota_gb <= 102400
    error_message = "file_share_quota_gb must be between 1 and 102400."
  }
}

variable "file_share_name" {
  type        = string
  description = "Azure Files share name. Empty derives <prefix>-ccf-data."
  default     = ""

  validation {
    condition     = var.file_share_name == "" || can(regex("^[a-z0-9](?:[a-z0-9-]{1,61}[a-z0-9])$", var.file_share_name))
    error_message = "file_share_name must be empty or a valid 3-63 character lowercase Azure file share name."
  }
}

variable "storage_allowed_subnet_keys" {
  type        = list(string)
  description = "Optional private_subnets keys allowed through the storage firewall. Leave [] for the module's default Azure network access."
  default     = []

  validation {
    condition     = alltrue([for key in var.storage_allowed_subnet_keys : contains(keys(var.private_subnets), key)])
    error_message = "Every storage_allowed_subnet_keys value must reference a private_subnets key."
  }
}

## =============================================================================
## OPTIONAL DNS
## =============================================================================

variable "create_private_dns_zones" {
  type        = bool
  description = "Keep false for no private DNS zones. Set true to create/link private_dns_zone_names to the VNet."
  default     = false

  validation {
    condition     = !var.create_private_dns_zones || length(var.private_dns_zone_names) > 0
    error_message = "private_dns_zone_names must not be empty when create_private_dns_zones is true."
  }
}

variable "private_dns_zone_names" {
  type        = set(string)
  description = "Conditional private DNS zone names. Populate when create_private_dns_zones=true; otherwise leave []."
  default     = []
}

variable "create_public_dns_zone" {
  type        = bool
  description = "Keep false for no public DNS zone. Set true only with public_dns_zone_name."
  default     = false
}

variable "public_dns_zone_name" {
  type        = string
  description = "Conditional public DNS zone name. Required when create_public_dns_zone=true; otherwise leave empty."
  default     = ""

  validation {
    condition     = !var.create_public_dns_zone || can(regex("^[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$", var.public_dns_zone_name))
    error_message = "public_dns_zone_name must be a valid DNS name when create_public_dns_zone is true."
  }
}

variable "create_parent_dns_delegation" {
  type        = bool
  description = "Optional public DNS choice. Set true to create an NS delegation in an existing parent zone; requires create_public_dns_zone=true and all parent settings."
  default     = false

  validation {
    condition     = !var.create_parent_dns_delegation || var.create_public_dns_zone
    error_message = "create_parent_dns_delegation requires create_public_dns_zone."
  }
}

variable "parent_dns_zone_name" {
  type        = string
  description = "Conditional existing parent public DNS zone name used when create_parent_dns_delegation=true."
  default     = ""
}

variable "parent_dns_resource_group_name" {
  type        = string
  description = "Conditional resource group containing the parent public DNS zone, used when create_parent_dns_delegation=true."
  default     = ""
}

variable "delegation_record_name" {
  type        = string
  description = "Conditional child label delegated in the parent zone, for example csk."
  default     = ""
}

## =============================================================================
## DOWNSTREAM WORKLOAD IDENTITY AND CREDENTIAL HANDOFF
## =============================================================================

variable "create_workload_identity" {
  type        = bool
  description = "Create the downstream Entra application/service principal. Enabled by default; set false with the dependent secret/bundle switches to opt out."
  default     = true
}

variable "workload_identity_display_name" {
  type        = string
  description = "Optional Entra application display-name override. Leave empty to use <prefix>-csk-workload."
  default     = ""
}

variable "workload_identity_additional_owner_object_ids" {
  type        = set(string)
  description = "Optional additional Microsoft Entra owner UUIDs for team or break-glass access. The authenticated deployer is always included and duplicates are removed."
  default     = []

  validation {
    condition = alltrue([
      for object_id in var.workload_identity_additional_owner_object_ids :
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", object_id))
    ])
    error_message = "Every workload_identity_additional_owner_object_ids value must be a UUID."
  }
}

variable "workload_identity_role_names" {
  type        = set(string)
  description = "Authorization choice. Defaults to the product-guide Owner baseline; set [] for no assignment or use narrower approved Azure built-in roles."
  default     = ["Owner"]
}

variable "workload_identity_scope" {
  type        = string
  description = "Authorization scope. Leave empty for the current Azure subscription, or set a resource group/resource ID for narrower scope."
  default     = ""

  validation {
    condition     = var.workload_identity_scope == "" || can(regex("^/subscriptions/[0-9a-fA-F-]{36}(/|$)", var.workload_identity_scope))
    error_message = "workload_identity_scope must be empty or a valid Azure resource ID beginning with /subscriptions/<uuid>."
  }
}

variable "create_workload_identity_secret" {
  type        = bool
  description = "Security choice. Enabled by default to create a service-principal password stored in sensitive Terraform state; set false for a no-secret posture and also disable the local credential bundle."
  default     = true

  validation {
    condition     = !var.create_workload_identity_secret || var.create_workload_identity
    error_message = "create_workload_identity_secret requires create_workload_identity."
  }
}

variable "workload_identity_secret_end_date_relative" {
  type        = string
  description = "Relative workload secret lifetime added to its stable Terraform creation timestamp."
  default     = "2160h"
}

variable "workload_identity_graph_propagation_delay" {
  type        = string
  description = "Delay after Entra application creation before service-principal creation, mitigating an intermittent Microsoft Graph consistency/authorization 403. Set 0s to disable."
  default     = "30s"

  validation {
    condition     = can(regex("^[0-9]+(s|m)$", var.workload_identity_graph_propagation_delay))
    error_message = "workload_identity_graph_propagation_delay must be a Terraform duration in whole seconds or minutes, for example 30s or 1m."
  }
}

variable "workload_identity_secret_display_name" {
  type        = string
  description = "Entra workload password display name. Empty derives <prefix>-terraform-managed."
  default     = ""
}

variable "write_local_azure_credentials" {
  type        = bool
  description = "Security choice. Enabled by default to write a mode-0600 plaintext credential bundle; secure, transfer, rotate, and delete it, or set false for no local credential file."
  default     = true

  validation {
    condition = !var.write_local_azure_credentials || (
      var.create_workload_identity &&
      var.create_workload_identity_secret
    )
    error_message = "write_local_azure_credentials requires create_workload_identity and create_workload_identity_secret."
  }
}

## =============================================================================
## OPTIONAL HOSTED CCF REGISTRATION HANDOFF
## =============================================================================

variable "enable_hosted_ccf_registration" {
  type        = bool
  description = "Enable the optional hosted/managed CCF cloud-credential registration interface."
  default     = false
}

variable "hosted_ccf_mode" {
  type        = string
  description = "Choose one registration handoff mode: manual or contract. Neither makes a network call until an authoritative CCF API contract is available."
  default     = "manual"

  validation {
    condition     = contains(["manual", "contract"], var.hosted_ccf_mode)
    error_message = "hosted_ccf_mode must be manual or contract."
  }
}

variable "ccf_base_url" {
  type        = string
  description = "Conditional hosted CCF base URL. Populate only when enable_hosted_ccf_registration=true."
  default     = ""
}

variable "ccf_domain" {
  type        = string
  description = "Conditional hosted CCF domain or organization identifier. Populate only when registration is enabled."
  default     = ""
}

variable "ccf_robot_access_key" {
  type        = string
  description = "Conditional hosted CCF robot access key. Prefer a TF_VAR environment variable or secret store over tfvars."
  sensitive   = true
  default     = ""
}

variable "ccf_robot_secret_key" {
  type        = string
  description = "Conditional hosted CCF robot secret credential. Keep it out of tfvars and provide it through a secure TF_VAR environment variable or secret store."
  sensitive   = true
  default     = ""
}

variable "ccf_cloud_credential_name" {
  type        = string
  description = "Conditional hosted CCF cloud credential display name, used only when registration is enabled."
  default     = ""
}

variable "ccf_registration_path" {
  type        = string
  description = "Verified hosted CCF API path reserved for a future transport implementation. No default is assumed."
  default     = ""
}

variable "ccf_registration_method" {
  type        = string
  description = "Verified HTTP method reserved for a future transport implementation."
  default     = "POST"
}

variable "ccf_registration_headers_json" {
  type        = string
  description = "Verified JSON object of HTTP headers reserved for a future transport implementation."
  sensitive   = true
  default     = "{}"
}

variable "ccf_registration_payload_json" {
  type        = string
  description = "Verified JSON request body reserved for a future transport implementation."
  sensitive   = true
  default     = ""
}

## =============================================================================
## GENERATED ARTIFACTS
## =============================================================================

variable "write_csk_prereqs_json" {
  type        = bool
  description = "Keep true to write the non-secret prerequisites JSON artifact. Set false when another process owns artifact generation."
  default     = true
}

variable "write_cost_report" {
  type        = bool
  description = "Keep true to write the human-readable cost/assumption report without pricing API calls. Set false when another process owns it."
  default     = true
}

variable "artifact_directory" {
  type        = string
  description = "Optional directory for generated local artifacts. Leave as . to use the current working directory."
  default     = "."
}
