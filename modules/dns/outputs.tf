output "private_zone_ids" {
  value = { for name, zone in azurerm_private_dns_zone.this : name => zone.id }
}

output "public_zone_id" {
  value = var.create_public_zone ? azurerm_dns_zone.this[0].id : null
}

output "public_zone_name_servers" {
  value = var.create_public_zone ? azurerm_dns_zone.this[0].name_servers : []
}
