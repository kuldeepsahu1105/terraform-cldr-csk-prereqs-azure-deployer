resource "azurerm_private_dns_zone" "this" {
  for_each = var.create_private_zones ? var.private_zone_names : []

  name                = each.value
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each = azurerm_private_dns_zone.this

  name                  = "${var.prefix}-${substr(md5(each.key), 0, 8)}-link"
  resource_group_name   = var.resource_group_name
  private_dns_zone_name = each.value.name
  virtual_network_id    = var.vnet_id
  registration_enabled  = false
  tags                  = var.tags
}

resource "azurerm_dns_zone" "this" {
  count = var.create_public_zone ? 1 : 0

  name                = var.public_zone_name
  resource_group_name = var.resource_group_name
  tags                = var.tags
}

resource "azurerm_dns_ns_record" "delegation" {
  count = var.create_parent_delegation ? 1 : 0

  name                = var.delegation_record_name
  zone_name           = var.parent_zone_name
  resource_group_name = var.parent_zone_resource_group_name
  ttl                 = 300
  records             = azurerm_dns_zone.this[0].name_servers

  lifecycle {
    precondition {
      condition = (
        var.parent_zone_name != "" &&
        var.parent_zone_resource_group_name != "" &&
        var.delegation_record_name != "" &&
        lower(trimsuffix(var.public_zone_name, ".")) == lower("${var.delegation_record_name}.${trimsuffix(var.parent_zone_name, ".")}")
      )
      error_message = "Azure DNS delegation requires a parent zone, resource group, and relative record name matching the public child zone."
    }
  }
}
