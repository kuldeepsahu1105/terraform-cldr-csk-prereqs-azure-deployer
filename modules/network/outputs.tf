output "vnet_id" {
  value = local.vnet_id
}

output "location" {
  value = local.network_location
}

output "resource_names" {
  value = {
    vnet = local.vnet_name
    private_subnets = {
      for key, subnet in var.private_subnets :
      key => subnet.existing_id != "" ? null : (subnet.name != "" ? subnet.name : "${var.prefix}-awc-${key}-snet")
    }
    public_subnets = {
      for key, subnet in var.public_subnets :
      key => subnet.existing_id != "" ? null : (subnet.name != "" ? subnet.name : "${var.prefix}-awc-${key}-snet")
    }
    private_nsg   = "${var.prefix}-awc-private-nsg"
    public_nsg    = length(var.public_subnets) > 0 ? "${var.prefix}-awc-public-nsg" : null
    nat_gateway   = var.enable_nat_gateway ? "${var.prefix}-awc-nat" : null
    nat_public_ip = var.enable_nat_gateway ? "${var.prefix}-awc-nat-pip" : null
  }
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
