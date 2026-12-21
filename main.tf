locals {
  resource_group_name       = var.resource_group_name != "" ? var.resource_group_name : "${var.prefix}-awc-prereqs-rg"
  effective_subscription_id = data.azurerm_client_config.current.subscription_id
  effective_tenant_id       = data.azurerm_client_config.current.tenant_id
  default_dns_zone_name     = "${var.prefix}.${var.base_dns_domain}"
  public_dns_zone_name      = var.public_dns_zone_name != "" ? var.public_dns_zone_name : local.default_dns_zone_name
  private_dns_zone_names    = length(var.private_dns_zone_names) > 0 ? var.private_dns_zone_names : toset([local.default_dns_zone_name])
  common_tags = merge({
    ManagedBy   = "Terraform"
    Owner       = var.owner
    Environment = var.prefix
    Prefix      = var.prefix
    Deployment  = "${var.prefix}-csk-prereqs"
    Workload    = "Cloudera-CSK-CCF-AWC"
  }, var.tags)
}

resource "azurerm_resource_group" "this" {
  count = var.create_resource_group ? 1 : 0

  name     = local.resource_group_name
  location = var.location
  tags     = local.common_tags
}

data "azurerm_resource_group" "existing" {
  count = var.create_resource_group ? 0 : 1

  name = local.resource_group_name
}

locals {
  resource_group = var.create_resource_group ? azurerm_resource_group.this[0] : data.azurerm_resource_group.existing[0]
}

resource "tls_private_key" "admin" {
  count = var.create_admin_vm && var.admin_ssh_public_key == "" ? 1 : 0

  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "local_sensitive_file" "admin_ssh_key" {
  count = var.create_admin_vm && var.admin_ssh_public_key == "" ? 1 : 0

  filename        = "${path.root}/${var.prefix}-azure-bastion-ssh-key.pem"
  content         = tls_private_key.admin[0].private_key_pem
  file_permission = "0600"
}

resource "azurerm_application_security_group" "admin_http" {
  count = var.bastion_enable_http || var.bastion_http01_enabled ? 1 : 0

  name                = "${var.prefix}-admin-http-asg"
  location            = module.network.location
  resource_group_name = local.resource_group.name
  tags                = local.common_tags
}

resource "azurerm_network_interface_application_security_group_association" "admin_http" {
  count = var.bastion_enable_http || var.bastion_http01_enabled ? 1 : 0

  network_interface_id          = module.admin.admin_vm_nic_id
  application_security_group_id = azurerm_application_security_group.admin_http[0].id
}

module "network" {
  source = "./modules/network"

  prefix                            = var.prefix
  location                          = local.resource_group.location
  resource_group_name               = local.resource_group.name
  create_vnet                       = var.create_vnet
  vnet_name                         = var.vnet_name
  existing_vnet_name                = var.existing_vnet_name
  existing_vnet_resource_group_name = var.existing_vnet_resource_group_name != "" ? var.existing_vnet_resource_group_name : local.resource_group.name
  vnet_address_space                = var.vnet_address_space
  private_subnets                   = var.private_subnets
  public_subnets                    = var.public_subnets
  enable_nat_gateway                = var.enable_nat_gateway
  nat_gateway_idle_timeout          = var.nat_gateway_idle_timeout_minutes
  manage_nsg_associations           = var.manage_subnet_nsg_associations
  retain_public_nsg_associations    = var.retain_public_nsg_associations
  private_inbound_rules             = var.private_inbound_rules
  public_ingress_cidrs              = var.public_ingress_cidrs
  create_azure_bastion_subnet       = var.create_azure_bastion
  azure_bastion_subnet_cidr         = var.azure_bastion_subnet_cidr
  admin_source_cidrs                = var.admin_source_cidrs
  bastion_enable_http               = var.bastion_enable_http
  bastion_http01_enabled            = var.bastion_http01_enabled
  admin_http_asg_id                 = try(azurerm_application_security_group.admin_http[0].id, null)
  tags                              = local.common_tags
}

module "admin" {
  source = "./modules/admin"

  prefix                       = var.prefix
  location                     = module.network.location
  resource_group_name          = local.resource_group.name
  create_azure_bastion         = var.create_azure_bastion
  bastion_subnet_id            = module.network.azure_bastion_subnet_id
  create_admin_vm              = var.create_admin_vm
  bootstrap_admin_vm           = var.bootstrap_admin_vm
  install_admin_vm_dns_toolkit = var.install_admin_vm_dns_toolkit
  admin_vm_subnet_id           = lookup(module.network.all_subnet_ids, var.admin_vm_subnet_key, "")
  admin_vm_size                = var.admin_vm_size
  admin_username               = var.admin_username
  admin_ssh_public_key         = var.admin_ssh_public_key != "" ? var.admin_ssh_public_key : (var.create_admin_vm ? tls_private_key.admin[0].public_key_openssh : "")
  create_admin_public_ip       = var.admin_vm_public_ip
  tags                         = local.common_tags
}

module "storage" {
  source = "./modules/storage"

  prefix                   = var.prefix
  location                 = local.resource_group.location
  resource_group_name      = local.resource_group.name
  subscription_id          = local.effective_subscription_id
  create_storage_account   = var.create_storage_account
  storage_account_name     = var.storage_account_name
  create_blob_container    = var.create_blob_container
  blob_container_name      = var.blob_container_name
  create_file_share        = var.create_file_share
  file_share_name          = var.file_share_name
  file_share_quota_gb      = var.file_share_quota_gb
  create_nfs_file_share    = var.create_nfs_file_share
  nfs_storage_account_name = var.nfs_storage_account_name
  nfs_file_share_name      = var.nfs_file_share_name
  nfs_file_share_quota_gb  = var.nfs_file_share_quota_gb
  nfs_location             = module.network.location
  nfs_private_endpoint_subnet_id = lookup(
    module.network.private_subnet_ids,
    var.nfs_private_endpoint_subnet_key,
    "",
  )
  nfs_private_dns_zone_id = var.nfs_private_dns_zone_id
  vnet_id                 = module.network.vnet_id
  allowed_subnet_ids = [
    for key in var.storage_allowed_subnet_keys : module.network.private_subnet_ids[key]
  ]
  tags = local.common_tags
}

module "dns" {
  source = "./modules/dns"

  prefix                          = var.prefix
  resource_group_name             = local.resource_group.name
  vnet_id                         = module.network.vnet_id
  create_private_zones            = var.create_private_dns_zones
  private_zone_names              = local.private_dns_zone_names
  create_public_zone              = var.create_public_dns_zone
  public_zone_name                = local.public_dns_zone_name
  create_parent_delegation        = var.create_parent_dns_delegation && var.parent_dns_provider == "azure"
  parent_zone_name                = var.parent_dns_zone_name
  parent_zone_resource_group_name = var.parent_dns_resource_group_name
  delegation_record_name          = var.delegation_record_name
  tags                            = local.common_tags
}

module "identity" {
  source = "./modules/identity"

  prefix                     = var.prefix
  create_identity            = var.create_workload_identity
  display_name               = var.workload_identity_display_name
  owner_object_ids           = setunion(var.workload_identity_additional_owner_object_ids, [data.azuread_client_config.current.object_id])
  role_names                 = var.workload_identity_role_names
  role_scope                 = local.workload_role_scope
  create_client_secret       = var.create_workload_identity_secret
  client_secret_display_name = var.workload_identity_secret_display_name
  secret_end_date_relative   = var.workload_identity_secret_end_date_relative
  graph_propagation_delay    = var.workload_identity_graph_propagation_delay
}

module "hosted_ccf_registration" {
  source = "./modules/hosted_ccf_registration"

  enabled                   = var.enable_hosted_ccf_registration
  mode                      = var.hosted_ccf_mode
  ccf_base_url              = var.ccf_base_url
  ccf_domain                = var.ccf_domain
  robot_access_key          = var.ccf_robot_access_key
  robot_secret_key          = var.ccf_robot_secret_key
  cloud_credential_name     = var.ccf_cloud_credential_name
  azure_client_id           = module.identity.client_id
  azure_client_secret       = module.identity.client_secret
  azure_tenant_id           = local.effective_tenant_id
  azure_subscription_id     = local.effective_subscription_id
  registration_path         = var.ccf_registration_path
  registration_method       = var.ccf_registration_method
  registration_headers_json = var.ccf_registration_headers_json
  registration_payload_json = var.ccf_registration_payload_json
}
