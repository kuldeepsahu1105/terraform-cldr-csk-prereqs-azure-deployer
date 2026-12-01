output "storage_account_id" {
  value = var.create_storage_account ? azurerm_storage_account.this[0].id : null
}

output "primary_blob_endpoint" {
  value = var.create_storage_account ? azurerm_storage_account.this[0].primary_blob_endpoint : null
}

output "container_name" {
  value = var.create_storage_account && var.create_blob_container ? azurerm_storage_container.this[0].name : null
}

output "file_share_name" {
  value = var.create_storage_account && var.create_file_share ? azurerm_storage_share.this[0].name : null
}

output "file_share_resource_group_name" {
  value = var.create_storage_account && var.create_file_share ? azurerm_storage_account.this[0].resource_group_name : null
}

output "nfs_storage_account_id" {
  value = var.create_nfs_file_share ? azurerm_storage_account.nfs[0].id : null
}

output "nfs_file_share_name" {
  value = var.create_nfs_file_share ? azurerm_storage_share.nfs[0].name : null
}

output "nfs_file_share_resource_group_name" {
  value = var.create_nfs_file_share ? azurerm_storage_account.nfs[0].resource_group_name : null
}

output "nfs_private_endpoint_id" {
  value = var.create_nfs_file_share ? azurerm_private_endpoint.nfs[0].id : null
}

output "nfs_private_dns_zone_id" {
  value = var.create_nfs_file_share ? local.nfs_private_dns_zone_id : null
}

output "resource_names" {
  value = {
    storage_account     = local.account_name
    blob_container      = local.blob_container_name
    file_share          = local.file_share_name
    nfs_storage_account = local.nfs_account_name
    nfs_file_share      = local.nfs_share_name
  }
}
