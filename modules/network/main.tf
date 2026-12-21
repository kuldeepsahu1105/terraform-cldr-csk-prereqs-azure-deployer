locals {
  requested_vnet_name     = var.vnet_name != "" ? var.vnet_name : "${var.prefix}-awc-vnet"
  managed_private_subnets = { for key, subnet in var.private_subnets : key => subnet if subnet.existing_id == "" }
  managed_public_subnets  = { for key, subnet in var.public_subnets : key => subnet if subnet.existing_id == "" }
}

resource "azurerm_virtual_network" "this" {
  count = var.create_vnet ? 1 : 0

  name                = local.requested_vnet_name
  location            = var.location
  resource_group_name = var.resource_group_name
  address_space       = var.vnet_address_space
  tags                = var.tags
}

data "azurerm_virtual_network" "existing" {
  count = var.create_vnet ? 0 : 1

  name                = var.existing_vnet_name
  resource_group_name = var.existing_vnet_resource_group_name
}

locals {
  vnet_id                  = var.create_vnet ? azurerm_virtual_network.this[0].id : data.azurerm_virtual_network.existing[0].id
  vnet_name                = var.create_vnet ? azurerm_virtual_network.this[0].name : data.azurerm_virtual_network.existing[0].name
  vnet_resource_group_name = var.create_vnet ? var.resource_group_name : var.existing_vnet_resource_group_name
  network_location         = var.create_vnet ? var.location : data.azurerm_virtual_network.existing[0].location
}

resource "azurerm_subnet" "private" {
  for_each = local.managed_private_subnets

  name                 = each.value.name != "" ? each.value.name : "${var.prefix}-awc-${each.key}-snet"
  resource_group_name  = local.vnet_resource_group_name
  virtual_network_name = local.vnet_name
  address_prefixes     = each.value.address_prefixes
  service_endpoints    = each.value.service_endpoints

  dynamic "delegation" {
    for_each = each.value.delegations

    content {
      name = delegation.value.name

      service_delegation {
        name    = delegation.value.service
        actions = delegation.value.actions
      }
    }
  }
}

resource "azurerm_subnet" "public" {
  for_each = local.managed_public_subnets

  name                 = each.value.name != "" ? each.value.name : "${var.prefix}-awc-${each.key}-snet"
  resource_group_name  = local.vnet_resource_group_name
  virtual_network_name = local.vnet_name
  address_prefixes     = each.value.address_prefixes
}

resource "azurerm_subnet" "bastion" {
  count = var.create_azure_bastion_subnet ? 1 : 0

  name                 = "AzureBastionSubnet"
  resource_group_name  = local.vnet_resource_group_name
  virtual_network_name = local.vnet_name
  address_prefixes     = [var.azure_bastion_subnet_cidr]
}

locals {
  private_subnet_ids = {
    for key, subnet in var.private_subnets :
    key => subnet.existing_id != "" ? subnet.existing_id : azurerm_subnet.private[key].id
  }
  public_subnet_ids = {
    for key, subnet in var.public_subnets :
    key => subnet.existing_id != "" ? subnet.existing_id : azurerm_subnet.public[key].id
  }
  all_subnet_ids = merge(local.private_subnet_ids, local.public_subnet_ids)
}

resource "azurerm_network_security_group" "private" {
  name                = "${var.prefix}-awc-private-nsg"
  location            = local.network_location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  dynamic "security_rule" {
    for_each = {
      for rule in var.private_inbound_rules : rule.name => merge(rule, {
        singleton_service_tag = length(rule.source_address_prefixes) == 1 ? can(regex("^[A-Za-z][A-Za-z0-9._-]*$", rule.source_address_prefixes[0])) : false
      })
    }

    content {
      name                       = security_rule.value.name
      priority                   = security_rule.value.priority
      direction                  = "Inbound"
      access                     = security_rule.value.access
      protocol                   = security_rule.value.protocol
      source_port_range          = security_rule.value.source_port_range
      destination_port_ranges    = security_rule.value.destination_port_ranges
      source_address_prefix      = security_rule.value.singleton_service_tag ? security_rule.value.source_address_prefixes[0] : null
      source_address_prefixes    = security_rule.value.singleton_service_tag ? null : security_rule.value.source_address_prefixes
      destination_address_prefix = security_rule.value.destination_address_prefix
    }
  }
}

resource "azurerm_network_security_group" "public" {
  count = length(var.public_subnets) > 0 ? 1 : 0

  name                = "${var.prefix}-awc-public-nsg"
  location            = local.network_location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  lifecycle {
    precondition {
      condition = !(var.bastion_enable_http || var.bastion_http01_enabled) || (
        try(trimspace(var.admin_http_asg_id), "") != "" &&
        (var.manage_nsg_associations || var.retain_public_nsg_associations || length(var.public_ingress_cidrs) > 0)
      )
      error_message = "Admin HTTP requires a dedicated ASG and a managed public subnet NSG association."
    }
  }

  dynamic "security_rule" {
    for_each = length(var.admin_source_cidrs) > 0 ? [1] : []

    content {
      name                       = "AllowAdminSSH"
      priority                   = 100
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "22"
      source_address_prefixes    = var.admin_source_cidrs
      destination_address_prefix = "*"
    }
  }

  dynamic "security_rule" {
    for_each = {
      for family, cidrs in {
        IPv4 = [for cidr in var.admin_source_cidrs : cidr if !strcontains(cidr, ":")]
        IPv6 = [for cidr in var.admin_source_cidrs : cidr if strcontains(cidr, ":")]
      } : family => cidrs if var.bastion_enable_http && length(cidrs) > 0
    }

    content {
      name                                       = "AllowAdminHTTP${security_rule.key}"
      priority                                   = security_rule.key == "IPv4" ? 140 : 150
      direction                                  = "Inbound"
      access                                     = "Allow"
      protocol                                   = "Tcp"
      source_port_range                          = "*"
      destination_port_range                     = "80"
      source_address_prefixes                    = security_rule.value
      destination_application_security_group_ids = [var.admin_http_asg_id]
    }
  }

  dynamic "security_rule" {
    for_each = var.bastion_http01_enabled ? [1] : []

    content {
      name                                       = "AllowAdminHTTP01"
      priority                                   = 160
      direction                                  = "Inbound"
      access                                     = "Allow"
      protocol                                   = "Tcp"
      source_port_range                          = "*"
      destination_port_range                     = "80"
      source_address_prefix                      = "0.0.0.0/0"
      destination_application_security_group_ids = [var.admin_http_asg_id]
    }
  }

  dynamic "security_rule" {
    for_each = length(var.admin_source_cidrs) > 0 ? [1] : []

    content {
      name                       = "AllowAdminHTTPS"
      priority                   = 110
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "443"
      source_address_prefixes    = var.admin_source_cidrs
      destination_address_prefix = "*"
    }
  }

  dynamic "security_rule" {
    for_each = {
      for family, cidrs in {
        IPv4 = [for cidr in var.public_ingress_cidrs : cidr if !strcontains(cidr, ":")]
        IPv6 = [for cidr in var.public_ingress_cidrs : cidr if strcontains(cidr, ":")]
      } : family => cidrs if length(cidrs) > 0
    }

    content {
      name                       = "AllowPublicIngress${security_rule.key}"
      priority                   = security_rule.key == "IPv4" ? 120 : 130
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "*"
      source_port_range          = "*"
      destination_port_range     = "*"
      source_address_prefixes    = security_rule.value
      destination_address_prefix = "*"
    }
  }
}

resource "azurerm_subnet_network_security_group_association" "private" {
  for_each = var.manage_nsg_associations ? local.private_subnet_ids : {}

  subnet_id                 = each.value
  network_security_group_id = azurerm_network_security_group.private.id
}

data "azurerm_subnet" "public_association" {
  for_each = var.manage_nsg_associations || var.retain_public_nsg_associations || length(var.public_ingress_cidrs) > 0 ? var.public_subnets : {}

  name                 = each.value.existing_id != "" ? try(split("/", each.value.existing_id)[10], "") : azurerm_subnet.public[each.key].name
  virtual_network_name = each.value.existing_id != "" ? try(split("/", each.value.existing_id)[8], "") : azurerm_subnet.public[each.key].virtual_network_name
  resource_group_name  = each.value.existing_id != "" ? try(split("/", each.value.existing_id)[4], "") : azurerm_subnet.public[each.key].resource_group_name
}

resource "azurerm_subnet_network_security_group_association" "public" {
  for_each = var.manage_nsg_associations || var.retain_public_nsg_associations || length(var.public_ingress_cidrs) > 0 ? local.public_subnet_ids : {}

  subnet_id                 = each.value
  network_security_group_id = azurerm_network_security_group.public[0].id

  lifecycle {
    prevent_destroy = true

    precondition {
      condition = (
        try(trimspace(data.azurerm_subnet.public_association[each.key].network_security_group_id), "") == "" ||
        try(lower(data.azurerm_subnet.public_association[each.key].network_security_group_id), "") == lower(azurerm_network_security_group.public[0].id)
      )
      error_message = "The public subnet already has a different NSG. Do not replace it; coordinate an explicit association ownership change before proceeding."
    }
    precondition {
      condition     = var.public_subnets[each.key].existing_id == "" || lower(data.azurerm_subnet.public_association[each.key].id) == lower(each.value)
      error_message = "The public subnet ID must identify a subnet in the active Azure subscription."
    }
  }
}

resource "azurerm_public_ip" "nat" {
  count = var.enable_nat_gateway ? 1 : 0

  name                = "${var.prefix}-awc-nat-pip"
  location            = local.network_location
  resource_group_name = var.resource_group_name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
  tags                = var.tags
}

resource "azurerm_nat_gateway" "this" {
  count = var.enable_nat_gateway ? 1 : 0

  name                    = "${var.prefix}-awc-nat"
  location                = local.network_location
  resource_group_name     = var.resource_group_name
  sku_name                = "Standard"
  idle_timeout_in_minutes = var.nat_gateway_idle_timeout
  zones                   = ["1"]
  tags                    = var.tags
}

resource "azurerm_nat_gateway_public_ip_association" "this" {
  count = var.enable_nat_gateway ? 1 : 0

  nat_gateway_id       = azurerm_nat_gateway.this[0].id
  public_ip_address_id = azurerm_public_ip.nat[0].id
}

resource "azurerm_subnet_nat_gateway_association" "private" {
  for_each = var.enable_nat_gateway ? local.private_subnet_ids : {}

  subnet_id      = each.value
  nat_gateway_id = azurerm_nat_gateway.this[0].id
}
