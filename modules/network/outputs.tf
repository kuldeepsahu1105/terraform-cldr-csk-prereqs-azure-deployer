output "vnet_id" {
  value = local.vnet_id
}

output "location" {
  value = local.network_location
}

output "private_subnet_ids" {
  value = local.private_subnet_ids
}

output "public_subnet_ids" {
  value = local.public_subnet_ids
}

output "all_subnet_ids" {
  value = local.all_subnet_ids
}

output "private_nsg_id" {
  value = azurerm_network_security_group.private.id
}

output "azure_bastion_subnet_id" {
  value = var.create_azure_bastion_subnet ? azurerm_subnet.bastion[0].id : null
}
