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
    condition = var.azure_subscription_id == null ? true : (
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_subscription_id)) &&
      var.azure_subscription_id != "00000000-0000-0000-0000-000000000000"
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
    condition = var.azure_tenant_id == null ? true : (
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_tenant_id)) &&
      var.azure_tenant_id != "00000000-0000-0000-0000-000000000000"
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
    condition = var.azure_client_id == null ? true : (
      can(regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", var.azure_client_id)) &&
      var.azure_client_id != "00000000-0000-0000-0000-000000000000"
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
  description = "Resource group to create or reuse. Empty uses <prefix>-awc-prereqs-rg when creating."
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
  description = "Created VNet name. Empty uses <prefix>-awc-vnet."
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
    condition = (
      length(var.private_subnets) + length(var.public_subnets) >= 2 &&
      length(var.private_subnets) > 0 &&
      alltrue([
        for key, subnet in var.private_subnets :
        (length(subnet.address_prefixes) > 0) != (length(trimspace(subnet.existing_id)) > 0) &&
        alltrue([for cidr in subnet.address_prefixes : can(cidrhost(cidr, 0))]) &&
        (
          subnet.existing_id != "" ||
          can(regex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$", subnet.name != "" ? subnet.name : "${var.prefix}-awc-${key}-snet"))
        )
      ])
    )
    error_message = "At least two private/public subnets are required. Each private subnet must set exactly one of address_prefixes or existing_id, and its explicit or prefix-derived name must be a valid Azure subnet name."
  }
}

variable "public_subnets" {
  type = map(object({
    name             = optional(string, "")
    address_prefixes = optional(list(string), [])
    existing_id      = optional(string, "")
  }))
  description = "Public-facing subnets to create or reuse. Azure public access requires a public IP or load balancer and appropriate NSG rules."
  default = {
    public-1 = {
      address_prefixes = ["10.42.0.0/24"]
    }
  }

  validation {
    condition = alltrue([
      for key, subnet in var.public_subnets :
      (length(subnet.address_prefixes) > 0) != (length(trimspace(subnet.existing_id)) > 0) &&
      alltrue([for cidr in subnet.address_prefixes : can(cidrhost(cidr, 0))]) &&
      (
        subnet.existing_id != "" ||
        can(regex("^[A-Za-z0-9][A-Za-z0-9_.-]{0,79}$", subnet.name != "" ? subnet.name : "${var.prefix}-awc-${key}-snet"))
      )
    ])
    error_message = "Each public subnet must set exactly one of address_prefixes or existing_id, and its explicit or prefix-derived name must be a valid Azure subnet name."
  }
}

variable "enable_nat_gateway" {
  type        = bool
  description = "Create a Standard NAT Gateway and attach it to all managed private subnets."
  default     = true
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

variable "retain_public_nsg_associations" {
  type        = bool
  description = "Manage public subnet NSG associations even when public ingress is empty and other subnet associations are externally managed."
  default     = false
}

variable "public_ingress_cidrs" {
  type        = list(string)
  description = "Explicit IPv4/IPv6 CIDRs allowed all IP protocols and ports into public subnets. Empty disables this additional rule."
  default     = []

  validation {
    condition = (
      alltrue([for cidr in var.public_ingress_cidrs : can(cidrhost(cidr, 0))]) &&
      (length(var.public_ingress_cidrs) == 0 || length(var.public_subnets) > 0)
    )
    error_message = "public_ingress_cidrs must contain valid IPv4 or IPv6 CIDRs and requires at least one public subnet when nonempty."
  }

  validation {
    condition     = alltrue([for cidr in var.public_ingress_cidrs : !try(can(cidrhost(cidr, 0)) && tonumber(split("/", cidr)[1]) == 0, false)])
    error_message = "public_ingress_cidrs must not contain an unrestricted IPv4 or IPv6 /0 network."
  }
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
  description = "Optional explicit inbound rules for the private subnet NSG. Leave [] to add none; use approved ports and CIDRs or a singleton Azure service tag."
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

  validation {
    condition = alltrue(flatten([
      for rule in var.private_inbound_rules : [
        for source in rule.source_address_prefixes :
        lower(trimspace(rule.access)) == "deny" || !try(can(cidrhost(source, 0)) && tonumber(split("/", source)[1]) == 0, false)
      ]
    ]))
    error_message = "Allow rules in private_inbound_rules must not contain an unrestricted IPv4 or IPv6 /0 source."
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
  description = "Create an Ubuntu admin VM in admin_vm_subnet_key."
  default     = true
}

variable "bootstrap_admin_vm" {
  type        = bool
  description = "Install CSK administration prerequisites on the admin VM and wait for bootstrap readiness."
  default     = true

  validation {
    condition     = !var.bootstrap_admin_vm || var.create_admin_vm
    error_message = "bootstrap_admin_vm requires create_admin_vm = true."
  }
}

variable "install_admin_vm_dns_toolkit" {
  type        = bool
  description = "Install the local Azure DNS/Caddy toolkit on the bootstrapped admin VM."
  default     = true

  validation {
    condition     = !var.install_admin_vm_dns_toolkit || var.bootstrap_admin_vm
    error_message = "install_admin_vm_dns_toolkit requires bootstrap_admin_vm = true."
  }
}

variable "admin_vm_subnet_key" {
  type        = string
  description = "Key from private_subnets or public_subnets used for the admin VM."
  default     = "public-1"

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
  description = "Existing OpenSSH public key for the admin VM. Empty generates a new key and writes its private half to the execution directory."
  default     = ""

  validation {
    condition     = var.admin_ssh_public_key == "" || can(regex("^ssh-(rsa|ed25519|ecdsa-[^ ]+) ", trimspace(var.admin_ssh_public_key)))
    error_message = "admin_ssh_public_key must be empty or a valid OpenSSH public key."
  }
}

variable "admin_vm_public_ip" {
  type        = bool
  description = "Attach a public IP to the admin VM. Prefer Azure Bastion or private connectivity."
  default     = true
}

variable "bastion_enable_http" {
  type        = bool
  description = "Allow TCP 80 to the admin VM from admin_source_cidrs. Independent of application HTTP-01."
  default     = false
  nullable    = false

  validation {
    condition = !var.bastion_enable_http || (
      var.create_admin_vm &&
      contains(keys(var.public_subnets), var.admin_vm_subnet_key) &&
      (var.manage_subnet_nsg_associations || var.retain_public_nsg_associations || length(var.public_ingress_cidrs) > 0) &&
      length(var.admin_source_cidrs) > 0
    )
    error_message = "bastion_enable_http requires an admin VM in a public subnet, a managed public NSG association, and nonempty admin_source_cidrs."
  }
}

variable "bastion_http01_enabled" {
  type        = bool
  description = "Allow public IPv4 TCP 80 to the admin VM for HTTP-01. Independent of application HTTP-01."
  default     = false
  nullable    = false

  validation {
    condition = !var.bastion_http01_enabled || (
      var.create_admin_vm &&
      var.admin_vm_public_ip &&
      contains(keys(var.public_subnets), var.admin_vm_subnet_key) &&
      (var.manage_subnet_nsg_associations || var.retain_public_nsg_associations || length(var.public_ingress_cidrs) > 0)
    )
    error_message = "bastion_http01_enabled requires a public-IP admin VM in a public subnet with a managed public NSG association."
  }
}

variable "admin_source_cidrs" {
  type        = list(string)
  description = "CIDRs allowed SSH and HTTPS access to the public subnet. Override to match your approved network."
  default = [
    "137.83.231.11/32",
    "137.83.231.109/32",
    "208.127.31.11/32",
    "208.127.31.110/32",
  ]

  validation {
    condition = (
      (!var.admin_vm_public_ip || length(var.admin_source_cidrs) > 0) &&
      alltrue([for cidr in var.admin_source_cidrs : can(cidrhost(cidr, 0))])
    )
    error_message = "admin_source_cidrs must contain valid CIDRs and must not be empty when admin_vm_public_ip is true."
  }

  validation {
    condition     = alltrue([for cidr in var.admin_source_cidrs : !try(can(cidrhost(cidr, 0)) && tonumber(split("/", cidr)[1]) == 0, false)])
    error_message = "admin_source_cidrs must not contain an unrestricted IPv4 or IPv6 /0 network."
  }
}

## =============================================================================
## OPTIONAL STORAGE
## =============================================================================

variable "create_storage_account" {
  type        = bool
  description = "Create an encrypted StorageV2 account for downstream CCF/AWC artifacts."
  default     = true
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

variable "create_nfs_file_share" {
  type        = bool
  description = "Create a dedicated Premium FileStorage account with an NFS Azure Files share and private endpoint for CCF shared storage."
  default     = true
}

variable "nfs_storage_account_name" {
  type        = string
  description = "Globally unique Premium FileStorage account name. Empty derives a name from prefix and subscription."
  default     = ""

  validation {
    condition     = var.nfs_storage_account_name == "" || can(regex("^[a-z0-9]{3,24}$", var.nfs_storage_account_name))
    error_message = "nfs_storage_account_name must be empty or 3-24 lowercase alphanumeric characters."
  }
}

variable "nfs_file_share_name" {
  type        = string
  description = "NFS Azure Files share name. Empty derives <prefix>-ccf-data."
  default     = ""

  validation {
    condition     = var.nfs_file_share_name == "" || can(regex("^[a-z0-9](?:[a-z0-9-]{1,61}[a-z0-9])$", var.nfs_file_share_name))
    error_message = "nfs_file_share_name must be empty or a valid 3-63 character lowercase Azure file share name."
  }
}

variable "nfs_file_share_quota_gb" {
  type        = number
  description = "Provisioned capacity quota in GiB for the Premium NFS Azure Files share."
  default     = 100

  validation {
    condition     = var.nfs_file_share_quota_gb >= 100 && var.nfs_file_share_quota_gb <= 102400
    error_message = "nfs_file_share_quota_gb must be between 100 and 102400 GiB."
  }
}

variable "nfs_private_endpoint_subnet_key" {
  type        = string
  description = "Private subnet key where the NFS storage private endpoint is created."
  default     = "private-2"

  validation {
    condition     = !var.create_nfs_file_share || contains(keys(var.private_subnets), var.nfs_private_endpoint_subnet_key)
    error_message = "nfs_private_endpoint_subnet_key must reference a configured private_subnets entry when create_nfs_file_share is true."
  }
}

variable "nfs_private_dns_zone_id" {
  type        = string
  description = "Optional existing privatelink.file.core.windows.net zone ID. When set, the zone must already be linked to the VNet."
  default     = ""

  validation {
    condition = var.nfs_private_dns_zone_id == "" || can(regex(
      "(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/privateDnsZones/privatelink\\.file\\.core\\.windows\\.net$",
      var.nfs_private_dns_zone_id
    ))
    error_message = "nfs_private_dns_zone_id must be empty or the resource ID of a privatelink.file.core.windows.net private DNS zone."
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

variable "base_dns_domain" {
  type        = string
  description = "Owned base domain for default application DNS zones: <prefix>.<base_dns_domain>."
  default     = ""

  validation {
    condition = (
      (var.base_dns_domain == "" || (
        length(var.base_dns_domain) <= 253 &&
        can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$", var.base_dns_domain))
      )) &&
      (!(var.create_public_dns_zone && var.public_dns_zone_name == "") &&
        !(var.create_private_dns_zones && length(var.private_dns_zone_names) == 0) || (
          var.base_dns_domain != "" && length("${var.prefix}.${var.base_dns_domain}") <= 253
      ))
    )
    error_message = "Set base_dns_domain to an owned lowercase DNS domain when an enabled zone has no explicit name; the derived <prefix>.<base_dns_domain> must be at most 253 characters."
  }
}

variable "create_private_dns_zones" {
  type        = bool
  description = "Create and link private DNS zones to the VNet."
  default     = true
}

variable "private_dns_zone_names" {
  type        = set(string)
  description = "Private DNS zone names to create and link. Empty derives the application zone from base_dns_domain."
  default     = []

  validation {
    condition = !var.create_private_dns_zones || alltrue([
      for name in var.private_dns_zone_names : length(name) <= 253 && can(regex("(?i)^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$", name))
    ])
    error_message = "private_dns_zone_names must contain valid DNS names."
  }
}

variable "create_public_dns_zone" {
  type        = bool
  description = "Create a public Azure DNS zone."
  default     = true
}

variable "public_dns_zone_name" {
  type        = string
  description = "Public DNS zone name. Empty derives the application zone from base_dns_domain."
  default     = ""

  validation {
    condition     = !var.create_public_dns_zone || var.public_dns_zone_name == "" || (length(var.public_dns_zone_name) <= 253 && can(regex("(?i)^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$", var.public_dns_zone_name)))
    error_message = "public_dns_zone_name must be empty or a valid DNS name."
  }
}

variable "dns_public_zone_resource_ids" {
  type        = set(string)
  description = "Additional existing public Azure DNS zone resource IDs where the workload identity and admin VM may manage A records."
  default     = []

  validation {
    condition = alltrue([
      for id in var.dns_public_zone_resource_ids :
      can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/dnsZones/[^/]+$", id))
    ])
    error_message = "dns_public_zone_resource_ids must contain full public Azure DNS zone resource IDs."
  }
}

variable "dns_private_zone_resource_ids" {
  type        = set(string)
  description = "Additional existing private Azure DNS zone resource IDs where the workload identity and admin VM may manage A records."
  default     = []

  validation {
    condition = alltrue([
      for id in var.dns_private_zone_resource_ids :
      can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.Network/privateDnsZones/[^/]+$", id))
    ])
    error_message = "dns_private_zone_resource_ids must contain full private Azure DNS zone resource IDs."
  }
}

variable "create_parent_dns_delegation" {
  type        = bool
  description = "Create an NS delegation in the selected existing parent zone. Set false for manual delegation."
  default     = true

  validation {
    condition     = !var.create_parent_dns_delegation || var.create_public_dns_zone
    error_message = "create_parent_dns_delegation requires create_public_dns_zone."
  }
}

variable "parent_dns_provider" {
  type        = string
  description = "Provider for the existing parent DNS zone: route53 (default) or azure."
  default     = "route53"
  validation {
    condition     = contains(["route53", "azure"], var.parent_dns_provider)
    error_message = "parent_dns_provider must be route53 or azure."
  }
}

variable "route53_region" {
  type        = string
  description = "AWS provider region for Route 53."
  default     = "us-east-1"
}

variable "route53_access_key_id" {
  type        = string
  description = "AWS access key ID for Route 53 delegation; supply via TF_VAR_route53_access_key_id or protected tfvars."
  default     = ""
  sensitive   = true
  validation {
    condition     = !(var.create_parent_dns_delegation && var.parent_dns_provider == "route53") || length(trimspace(var.route53_access_key_id)) > 0
    error_message = "Set route53_access_key_id when Route 53 delegation is enabled."
  }
}

variable "route53_secret_access_key" {
  type        = string
  description = "AWS secret access key for Route 53 delegation; supply via TF_VAR_route53_secret_access_key or protected tfvars."
  default     = ""
  sensitive   = true
  validation {
    condition     = !(var.create_parent_dns_delegation && var.parent_dns_provider == "route53") || length(trimspace(var.route53_secret_access_key)) > 0
    error_message = "Set route53_secret_access_key when Route 53 delegation is enabled."
  }
}

variable "route53_session_token" {
  type        = string
  description = "Optional AWS session token for temporary Route 53 credentials; supply via TF_VAR_route53_session_token or protected tfvars."
  default     = ""
  sensitive   = true
}

variable "parent_dns_zone_name" {
  type        = string
  description = "Existing parent public DNS zone name in the selected provider."
  default     = ""
  validation {
    condition     = !var.create_parent_dns_delegation || can(regex("(?i)^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}\\.?$", var.parent_dns_zone_name))
    error_message = "parent_dns_zone_name must be a valid public parent DNS zone name when delegation is enabled."
  }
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
  description = "Azure built-in roles assigned to the workload service principal. Defaults to Contributor for CCF resource management plus Storage Blob Data Contributor for downstream blob data-plane operations; set [] for no assignment or use narrower approved roles."
  default     = ["Contributor", "Storage Blob Data Contributor"]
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
