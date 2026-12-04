output "private_zone_ids" {
  value = { for name, zone in azurerm_private_dns_zone.this : name => zone.id }
}

output "public_zone_id" {
  value = var.create_public_zone ? azurerm_dns_zone.this[0].id : null
}

output "public_zone_name_servers" {
  value = var.create_public_zone ? azurerm_dns_zone.this[0].name_servers : []
}

output "resource_names" {
  value = {
    private_vnet_links = {
      for zone_name in(var.create_private_zones ? var.private_zone_names : toset([])) :
      zone_name => "${var.prefix}-${substr(md5(zone_name), 0, 8)}-link"
    }
    public_zone     = var.create_public_zone ? var.public_zone_name : null
    delegation_name = var.create_parent_delegation ? var.delegation_record_name : null
  }
}
