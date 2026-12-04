mock_provider "azurerm" {
  mock_resource "azurerm_dns_zone" {
    defaults = {
      name_servers = ["ns1.example.net", "ns2.example.net"]
    }
  }
}

run "private_zone_is_linked_and_public_zone_is_created" {
  command = apply

  module {
    source = "./modules/dns"
  }

  variables {
    prefix                          = "test"
    resource_group_name             = "test-rg"
    vnet_id                         = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test"
    create_private_zones            = true
    private_zone_names              = ["ccfazure.test.example.com"]
    create_public_zone              = true
    public_zone_name                = "ccfazure.test.example.com"
    create_parent_delegation        = false
    parent_zone_name                = ""
    parent_zone_resource_group_name = ""
    delegation_record_name          = ""
    tags                            = {}
  }

  assert {
    condition = (
      azurerm_dns_zone.this[0].name == "ccfazure.test.example.com" &&
      azurerm_private_dns_zone_virtual_network_link.this["ccfazure.test.example.com"].virtual_network_id == var.vnet_id &&
      !azurerm_private_dns_zone_virtual_network_link.this["ccfazure.test.example.com"].registration_enabled &&
      length(azurerm_dns_ns_record.delegation) == 0 &&
      toset(output.public_zone_name_servers) == toset(["ns1.example.net", "ns2.example.net"]) &&
      output.public_zone_id != null &&
      contains(keys(output.private_zone_ids), "ccfazure.test.example.com")
    )
    error_message = "The application zones must be created with a non-registering VNet link and no delegation by default."
  }
}

run "azure_parent_delegation_must_match_child" {
  command = plan

  module {
    source = "./modules/dns"
  }

  variables {
    prefix                          = "test"
    resource_group_name             = "test-rg"
    vnet_id                         = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test"
    create_private_zones            = false
    private_zone_names              = []
    create_public_zone              = true
    public_zone_name                = "ccfazure.test.example.com"
    create_parent_delegation        = true
    parent_zone_name                = "example.com"
    parent_zone_resource_group_name = "parent-rg"
    delegation_record_name          = "wrong.test"
    tags                            = {}
  }
  expect_failures = [azurerm_dns_ns_record.delegation]
}
