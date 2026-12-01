locals {
  generated_name            = substr(lower(replace("${var.prefix}${substr(md5(var.subscription_id), 0, 8)}", "-", "")), 0, 24)
  account_name              = var.storage_account_name != "" ? var.storage_account_name : local.generated_name
  blob_container_name       = var.blob_container_name != "" ? var.blob_container_name : "${var.prefix}-ccf-artifacts"
  file_share_name           = var.file_share_name != "" ? var.file_share_name : "${var.prefix}-ccf-data"
  nfs_generated_name        = substr(lower(replace("${substr(var.prefix, 0, 12)}nfs${substr(md5(var.subscription_id), 0, 8)}", "-", "")), 0, 24)
  nfs_account_name          = var.nfs_storage_account_name != "" ? var.nfs_storage_account_name : local.nfs_generated_name
  nfs_share_name            = var.nfs_file_share_name != "" ? var.nfs_file_share_name : "${var.prefix}-ccf-data"
  nfs_private_dns_zone_name = "privatelink.file.core.windows.net"
  nfs_private_dns_zone_id = var.nfs_private_dns_zone_id != "" ? var.nfs_private_dns_zone_id : (
    var.create_nfs_file_share ? azurerm_private_dns_zone.nfs[0].id : null
  )
}

resource "azurerm_storage_account" "this" {
  count = var.create_storage_account ? 1 : 0

  name                            = local.account_name
  resource_group_name             = var.resource_group_name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "ZRS"
  account_kind                    = "StorageV2"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = true
  public_network_access_enabled   = true
  tags                            = var.tags

  network_rules {
    default_action             = length(var.allowed_subnet_ids) > 0 ? "Deny" : "Allow"
    bypass                     = ["AzureServices"]
    virtual_network_subnet_ids = var.allowed_subnet_ids
  }
}

resource "azurerm_storage_container" "this" {
  count = var.create_storage_account && var.create_blob_container ? 1 : 0

  name                  = local.blob_container_name
  storage_account_id    = azurerm_storage_account.this[0].id
  container_access_type = "private"
}

resource "azurerm_storage_share" "this" {
  count = var.create_storage_account && var.create_file_share ? 1 : 0

  name               = local.file_share_name
  storage_account_id = azurerm_storage_account.this[0].id
  quota              = var.file_share_quota_gb
  enabled_protocol   = "SMB"
}

resource "azurerm_storage_account" "nfs" {
  count = var.create_nfs_file_share ? 1 : 0

  name                            = local.nfs_account_name
  resource_group_name             = var.resource_group_name
  location                        = var.nfs_location
  account_tier                    = "Premium"
  account_replication_type        = "LRS"
  account_kind                    = "FileStorage"
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = false
  allow_nested_items_to_be_public = false
  public_network_access_enabled   = false
  tags                            = var.tags
}

resource "azurerm_storage_share" "nfs" {
  count = var.create_nfs_file_share ? 1 : 0

  name               = local.nfs_share_name
  storage_account_id = azurerm_storage_account.nfs[0].id
  quota              = var.nfs_file_share_quota_gb
  enabled_protocol   = "NFS"
}

resource "azurerm_private_dns_zone" "nfs" {
  count = var.create_nfs_file_share && var.nfs_private_dns_zone_id == "" ? 1 : 0

  name                = local.nfs_private_dns_zone_name
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "nfs" {
  count = var.create_nfs_file_share && var.nfs_private_dns_zone_id == "" ? 1 : 0

  name                  = "${var.prefix}-files-link"
  resource_group_name   = var.resource_group_name
  private_dns_zone_name = azurerm_private_dns_zone.nfs[0].name
  virtual_network_id    = var.vnet_id
  registration_enabled  = false
  tags                  = var.tags
}

resource "azurerm_private_endpoint" "nfs" {
  count = var.create_nfs_file_share ? 1 : 0

  name                = "${var.prefix}-ccf-files-pe"
  location            = var.nfs_location
  resource_group_name = var.resource_group_name
  subnet_id           = var.nfs_private_endpoint_subnet_id
  tags                = var.tags

  private_service_connection {
    name                           = "${var.prefix}-ccf-files-connection"
    private_connection_resource_id = azurerm_storage_account.nfs[0].id
    subresource_names              = ["file"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "file"
    private_dns_zone_ids = [local.nfs_private_dns_zone_id]
  }
}
