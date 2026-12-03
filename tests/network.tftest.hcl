mock_provider "azurerm" {}

run "public_admin_rules_restrict_ssh_and_https" {
  command = plan

  module {
    source = "./modules/network"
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
    enable_nat_gateway                = true
    nat_gateway_idle_timeout          = 10
    manage_nsg_associations           = true
    private_inbound_rules             = []
    create_azure_bastion_subnet       = false
    azure_bastion_subnet_cidr         = "10.42.250.0/26"
    admin_source_cidrs                = ["192.0.2.1/32"]
    tags                              = {}
  }

  assert {
    condition = alltrue([
      for port in ["22", "443"] : length([
        for rule in azurerm_network_security_group.public[0].security_rule : rule
        if rule.destination_port_range == port &&
        rule.access == "Allow" &&
        rule.source_address_prefixes == toset(["192.0.2.1/32"])
      ]) == 1
    ])
    error_message = "Public admin SSH and HTTPS must be restricted to the configured source CIDRs."
  }

  assert {
    condition = (
      azurerm_virtual_network.this[0].name == "test-awc-vnet" &&
      azurerm_subnet.private["private-1"].name == "test-awc-private-1-snet" &&
      azurerm_subnet.public["public-1"].name == "test-awc-public-1-snet" &&
      azurerm_network_security_group.public[0].name == "test-awc-public-nsg" &&
      azurerm_nat_gateway.this[0].name == "test-awc-nat" &&
      output.resource_names.private_subnets["private-1"] == azurerm_subnet.private["private-1"].name
    )
    error_message = "Created network resources and their reported names must use the AWC prefix."
  }
}
