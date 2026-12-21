mock_provider "azurerm" {
  mock_data "azurerm_subnet" {
    defaults = {
      network_security_group_id = ""
    }
  }
  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test-vnet/subnets/public"
    }
  }
  mock_resource "azurerm_network_security_group" {
    defaults = {
      id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkSecurityGroups/test-awc-public-nsg"
    }
  }
}

variables {
  prefix                            = "test"
  location                          = "eastus"
  resource_group_name               = "test-rg"
  create_vnet                       = true
  vnet_name                         = ""
  existing_vnet_name                = ""
  existing_vnet_resource_group_name = ""
  vnet_address_space                = ["10.42.0.0/16"]
  private_subnets                   = { private-1 = { address_prefixes = ["10.42.1.0/24"] } }
  public_subnets                    = { public-1 = { address_prefixes = ["10.42.0.0/24"] } }
  enable_nat_gateway                = false
  nat_gateway_idle_timeout          = 10
  manage_nsg_associations           = true
  create_azure_bastion_subnet       = false
  azure_bastion_subnet_cidr         = "10.42.250.0/26"
  admin_source_cidrs                = ["192.0.2.1/32"]
  tags                              = {}
}

run "fresh_tag" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    private_inbound_rules = [
      { name = "tag-allow", priority = 200, destination_port_ranges = ["443"], source_address_prefixes = ["AzureLoadBalancer"] },
    ]
  }
}

run "source_shapes" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    private_inbound_rules = [
      { name = "tag-allow", priority = 200, destination_port_ranges = ["443"], source_address_prefixes = ["AzureLoadBalancer"] },
      { name = "tag-deny", priority = 210, access = "Deny", destination_port_ranges = ["22"], source_address_prefixes = ["Storage.WestUS"] },
      { name = "cidrs", priority = 220, destination_port_ranges = ["80"], source_address_prefixes = ["192.0.2.0/24", "198.51.100.0/24"] },
      { name = "single-cidr", priority = 230, destination_port_ranges = ["80"], source_address_prefixes = ["192.0.2.0/24"] },
      { name = "mixed", priority = 240, destination_port_ranges = ["80"], source_address_prefixes = ["AzureLoadBalancer", "192.0.2.0/24"] },
      { name = "ipv6-cidr", priority = 250, destination_port_ranges = ["80"], source_address_prefixes = ["2001:db8::/32"] },
      { name = "deny-all", priority = 260, access = "Deny", destination_port_ranges = ["80"], source_address_prefixes = ["0.0.0.0/0"] },
    ]
  }
  assert {
    condition = alltrue([
      for spec in [
        { name = "tag-allow", tag = "AzureLoadBalancer", access = "Allow" },
        { name = "tag-deny", tag = "Storage.WestUS", access = "Deny" }
        ] : length([
          for rule in azurerm_network_security_group.private.security_rule : rule
          if rule.name == spec.name && rule.access == spec.access &&
          rule.source_address_prefix == spec.tag && rule.source_address_prefixes == null
      ]) == 1
    ])
    error_message = "Singleton service tags must use the singular prefix for Allow and Deny."
  }
  assert {
    condition = alltrue([
      for spec in [
        { name = "cidrs", sources = toset(["192.0.2.0/24", "198.51.100.0/24"]) },
        { name = "single-cidr", sources = toset(["192.0.2.0/24"]) },
        { name = "mixed", sources = toset(["AzureLoadBalancer", "192.0.2.0/24"]) },
        { name = "ipv6-cidr", sources = toset(["2001:db8::/32"]) },
        { name = "deny-all", sources = toset(["0.0.0.0/0"]) }
        ] : length([
          for rule in azurerm_network_security_group.private.security_rule : rule
          if rule.name == spec.name && rule.source_address_prefix == null &&
          rule.source_address_prefixes == spec.sources
      ]) == 1
    ])
    error_message = "CIDR and mixed lists must retain their plural source prefixes."
  }
}

run "apply_tag_rule" {
  command = apply
  module {
    source = "./modules/network"
  }
  variables {
    private_inbound_rules = [
      { name = "tag-allow", priority = 200, destination_port_ranges = ["443"], source_address_prefixes = ["AzureLoadBalancer"] },
    ]
  }
}

run "tag_rule_rerun" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    private_inbound_rules = [
      { name = "tag-allow", priority = 200, destination_port_ranges = ["443"], source_address_prefixes = ["AzureLoadBalancer"] },
    ]
  }
}
