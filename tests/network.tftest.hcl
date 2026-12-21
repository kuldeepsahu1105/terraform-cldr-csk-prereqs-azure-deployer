mock_provider "azurerm" {
  mock_data "azurerm_subnet" {
    override_during = plan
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
    override_during = plan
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
  enable_nat_gateway                = true
  nat_gateway_idle_timeout          = 10
  manage_nsg_associations           = true
  private_inbound_rules             = []
  create_azure_bastion_subnet       = false
  azure_bastion_subnet_cidr         = "10.42.250.0/26"
  admin_source_cidrs                = ["192.0.2.1/32"]
  tags                              = {}
}

run "public_admin_rules_restrict_ssh_and_https" {
  command = plan

  module {
    source = "./modules/network"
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
    condition     = length(azurerm_network_security_group.public[0].security_rule) == 2
    error_message = "Empty public ingress CIDRs must not add an all-protocol rule."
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

run "public_ingress_restricts_ipv4_and_ipv6" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs = ["192.0.2.0/24", "2001:db8:1::/48"]
  }

  assert {
    condition = alltrue([
      for spec in [
        { name = "AllowPublicIngressIPv4", cidrs = toset(["192.0.2.0/24"]), priority = 120 },
        { name = "AllowPublicIngressIPv6", cidrs = toset(["2001:db8:1::/48"]), priority = 130 }
        ] : length([
          for rule in azurerm_network_security_group.public[0].security_rule : rule
          if rule.name == spec.name && rule.priority == spec.priority &&
          rule.direction == "Inbound" && rule.access == "Allow" && rule.protocol == "*" &&
          rule.source_port_range == "*" && rule.destination_port_range == "*" &&
          rule.source_address_prefixes == spec.cidrs && rule.destination_address_prefix == "*"
      ]) == 1
    ]) && length(azurerm_network_security_group.public[0].security_rule) == 4
    error_message = "Ingress must allow every IP protocol and port only from the exact configured IPv4 and IPv6 CIDRs, without changing admin rules."
  }
}

run "trusted_admin_http_is_asg_scoped" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    bastion_enable_http = true
    admin_source_cidrs  = ["192.0.2.0/24", "2001:db8::/32"]
    admin_http_asg_id   = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/applicationSecurityGroups/admin-http"
  }
  assert {
    condition = alltrue([
      for spec in [
        { name = "AllowAdminHTTPIPv4", cidrs = toset(["192.0.2.0/24"]), priority = 140 },
        { name = "AllowAdminHTTPIPv6", cidrs = toset(["2001:db8::/32"]), priority = 150 },
        ] : length([
          for rule in azurerm_network_security_group.public[0].security_rule : rule
          if rule.name == spec.name && rule.priority == spec.priority &&
          rule.direction == "Inbound" && rule.access == "Allow" && rule.protocol == "Tcp" &&
          rule.destination_port_range == "80" && rule.source_address_prefixes == spec.cidrs &&
          rule.destination_address_prefix == null &&
          rule.destination_application_security_group_ids == toset([var.admin_http_asg_id])
      ]) == 1
    ]) && length([for rule in azurerm_network_security_group.public[0].security_rule : rule if rule.name == "AllowAdminHTTP01"]) == 0
    error_message = "Trusted HTTP must target only the admin ASG, split by source family, without enabling HTTP-01."
  }
}

run "public_http01_is_ipv4_asg_scoped" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    bastion_http01_enabled = true
    admin_http_asg_id      = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/applicationSecurityGroups/admin-http"
  }
  assert {
    condition = length([
      for rule in azurerm_network_security_group.public[0].security_rule : rule
      if rule.name == "AllowAdminHTTP01" && rule.priority == 160 &&
      rule.direction == "Inbound" && rule.access == "Allow" && rule.protocol == "Tcp" &&
      rule.destination_port_range == "80" && rule.source_address_prefix == "0.0.0.0/0" &&
      rule.destination_address_prefix == null &&
      rule.destination_application_security_group_ids == toset([var.admin_http_asg_id])
      ]) == 1 && length([
      for rule in azurerm_network_security_group.public[0].security_rule : rule
      if startswith(rule.name, "AllowAdminHTTPIPv")
    ]) == 0
    error_message = "Public HTTP-01 must allow only IPv4 TCP 80 to the admin ASG and must not enable trusted HTTP."
  }
}

run "admin_http_requires_managed_target" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    bastion_http01_enabled = true
  }
  expect_failures = [azurerm_network_security_group.public[0]]
}

run "no_ingress_leaves_unmanaged_associations_alone" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    manage_nsg_associations = false
  }
  assert {
    condition     = length(azurerm_subnet_network_security_group_association.public) == 0 && length(azurerm_subnet_network_security_group_association.private) == 0
    error_message = "With no ingress and association management disabled, no subnet association is created."
  }
}

run "public_ingress_works_with_unmanaged_associations" {
  command = apply
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs    = ["192.0.2.0/24"]
    manage_nsg_associations = false
    enable_nat_gateway      = false
  }
  assert {
    condition = (
      length(azurerm_subnet_network_security_group_association.public) == 1 &&
      length(azurerm_subnet_network_security_group_association.private) == 0 &&
      length([for rule in azurerm_network_security_group.public[0].security_rule : rule if rule.name == "AllowPublicIngressIPv4"]) == 1 &&
      length([for rule in azurerm_network_security_group.public[0].security_rule : rule if rule.name == "AllowPublicIngressIPv6"]) == 0
    )
    error_message = "IPv4 ingress must associate the public NSG without changing private associations or adding an IPv6 rule."
  }
}

run "public_ingress_rerun_preserves_association" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs    = ["192.0.2.0/24"]
    manage_nsg_associations = false
    enable_nat_gateway      = false
  }
  override_data {
    target          = data.azurerm_subnet.public_association["public-1"]
    override_during = plan
    values = {
      network_security_group_id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkSecurityGroups/test-awc-public-nsg"
    }
  }
  assert {
    condition = (
      length(azurerm_subnet_network_security_group_association.public) == 1 &&
      length(azurerm_subnet_network_security_group_association.private) == 0 &&
      data.azurerm_subnet.public_association["public-1"].network_security_group_id == azurerm_network_security_group.public[0].id
    )
    error_message = "A repeated plan must retain the managed public association without managing private associations."
  }
}

run "removing_ingress_retains_only_public_association" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs           = []
    manage_nsg_associations        = false
    retain_public_nsg_associations = true
    enable_nat_gateway             = false
  }
  override_data {
    target          = data.azurerm_subnet.public_association["public-1"]
    override_during = plan
    values = {
      network_security_group_id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkSecurityGroups/test-awc-public-nsg"
    }
  }
  assert {
    condition = (
      length(azurerm_subnet_network_security_group_association.public) == 1 &&
      length(azurerm_subnet_network_security_group_association.private) == 0 &&
      length([for rule in azurerm_network_security_group.public[0].security_rule : rule if startswith(rule.name, "AllowPublicIngress")]) == 0
    )
    error_message = "Removing ingress must retain the managed public association without managing private associations."
  }
}

run "apply_ingress_removal_with_retained_association" {
  command = apply
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs           = []
    manage_nsg_associations        = false
    retain_public_nsg_associations = true
    enable_nat_gateway             = false
  }
  override_data {
    target          = data.azurerm_subnet.public_association["public-1"]
    override_during = plan
    values = {
      network_security_group_id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkSecurityGroups/test-awc-public-nsg"
    }
  }
}

run "removed_ingress_rerun_retains_public_association" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs           = []
    manage_nsg_associations        = false
    retain_public_nsg_associations = true
    enable_nat_gateway             = false
  }
  override_data {
    target          = data.azurerm_subnet.public_association["public-1"]
    override_during = plan
    values = {
      network_security_group_id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkSecurityGroups/test-awc-public-nsg"
    }
  }
  assert {
    condition = (
      length(azurerm_subnet_network_security_group_association.public) == 1 &&
      length(azurerm_subnet_network_security_group_association.private) == 0 &&
      length([for rule in azurerm_network_security_group.public[0].security_rule : rule if startswith(rule.name, "AllowPublicIngress")]) == 0
    )
    error_message = "A repeated plan must preserve the public association and keep ingress rules removed."
  }
}

run "existing_different_public_nsg_is_rejected" {
  command = apply
  module {
    source = "./modules/network"
  }
  variables {
    public_ingress_cidrs    = ["192.0.2.0/24"]
    manage_nsg_associations = false
    enable_nat_gateway      = false
    public_subnets = {
      public-1 = {
        existing_id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test-vnet/subnets/public"
      }
    }
  }
  override_data {
    target          = data.azurerm_subnet.public_association["public-1"]
    override_during = plan
    values = {
      id                        = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/virtualNetworks/test-vnet/subnets/public"
      network_security_group_id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkSecurityGroups/other"
    }
  }
  expect_failures = [azurerm_subnet_network_security_group_association.public["public-1"]]
}
