locals {
  generated_name      = substr(lower(replace("${var.prefix}${substr(md5(var.subscription_id), 0, 8)}", "-", "")), 0, 24)
  account_name        = var.storage_account_name != "" ? var.storage_account_name : local.generated_name
  blob_container_name = var.blob_container_name != "" ? var.blob_container_name : "${var.prefix}-ccf-artifacts"
  file_share_name     = var.file_share_name != "" ? var.file_share_name : "${var.prefix}-ccf-data"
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
