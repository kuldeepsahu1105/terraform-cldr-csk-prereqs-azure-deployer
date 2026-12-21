mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "11111111-1111-1111-1111-111111111111"
      tenant_id       = "11111111-1111-1111-1111-111111111111"
    }
  }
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
  mock_resource "azurerm_network_interface" {
    defaults = {
      id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/networkInterfaces/test-admin-nic"
    }
  }
  mock_resource "azurerm_application_security_group" {
    defaults = {
      id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/applicationSecurityGroups/test-admin-http-asg"
    }
  }
  mock_resource "azurerm_public_ip" {
    defaults = {
      id = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/test-rg/providers/Microsoft.Network/publicIPAddresses/test-admin-pip"
    }
  }
}
mock_provider "azuread" {
  mock_data "azuread_client_config" {
    defaults = {
      client_id = "22222222-2222-2222-2222-222222222222"
      object_id = "33333333-3333-3333-3333-333333333333"
      tenant_id = "11111111-1111-1111-1111-111111111111"
    }
  }
}
mock_provider "aws" {}
mock_provider "local" {}
mock_provider "time" {}
mock_provider "tls" {}

variables {
  prefix                          = "test"
  admin_ssh_public_key            = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFXvYtHqlCP+JZDOm4XYxCso0lz8V1cShlNnmzLVF6qA test"
  admin_source_cidrs              = ["192.0.2.1/32"]
  enable_nat_gateway              = false
  bootstrap_admin_vm              = false
  install_admin_vm_dns_toolkit    = false
  create_storage_account          = false
  create_blob_container           = false
  create_nfs_file_share           = false
  create_public_dns_zone          = false
  create_private_dns_zones        = false
  create_parent_dns_delegation    = false
  create_workload_identity        = false
  create_workload_identity_secret = false
  write_local_azure_credentials   = false
  write_csk_prereqs_json          = false
  write_cost_report               = false
}

run "fresh_empty_public_nsg" {
  command = plan
  variables {
    admin_source_cidrs = []
    admin_vm_public_ip = false
  }
}

run "fresh_default" {
  command = plan
  assert {
    condition     = length(azurerm_application_security_group.admin_http) == 0 && length(azurerm_network_interface_application_security_group_association.admin_http) == 0
    error_message = "A fresh default deployment must not create an HTTP target or membership."
  }
}

run "fresh_http01" {
  command = plan
  variables {
    bastion_http01_enabled = true
  }
  assert {
    condition     = length(azurerm_application_security_group.admin_http) == 1 && length(azurerm_network_interface_application_security_group_association.admin_http) == 1
    error_message = "A fresh HTTP-01 deployment must create one dedicated target and one admin NIC association."
  }
}

run "initial_default" {
  command = apply
  assert {
    condition     = length(azurerm_application_security_group.admin_http) == 0 && length(azurerm_network_interface_application_security_group_association.admin_http) == 0
    error_message = "Default deployment must not create an HTTP target or update the admin NIC."
  }
}

run "default_rerun" {
  command = plan
  assert {
    condition     = length(azurerm_application_security_group.admin_http) == 0 && length(azurerm_network_interface_application_security_group_association.admin_http) == 0
    error_message = "An existing default deployment must not create an HTTP target or update its NIC."
  }
}

run "enable_http01" {
  command = plan
  variables {
    bastion_http01_enabled = true
  }
  assert {
    condition     = length(azurerm_application_security_group.admin_http) == 1 && length(azurerm_network_interface_application_security_group_association.admin_http) == 1
    error_message = "HTTP-01 must create one dedicated target and one admin NIC association."
  }
}

run "apply_http01" {
  command = apply
  variables {
    bastion_http01_enabled = true
  }
}

run "http01_rerun" {
  command = plan
  variables {
    bastion_http01_enabled = true
  }
}

run "plan_both" {
  command = plan
  variables {
    bastion_http01_enabled = true
    bastion_enable_http    = true
  }
}

run "enable_both" {
  command = apply
  variables {
    bastion_http01_enabled = true
    bastion_enable_http    = true
  }
}

run "disable_only_http01" {
  command = plan
  variables {
    bastion_enable_http = true
  }
  assert {
    condition     = length(azurerm_application_security_group.admin_http) == 1 && length(azurerm_network_interface_application_security_group_association.admin_http) == 1
    error_message = "Disabling public HTTP-01 must retain the target while trusted HTTP is enabled."
  }
}

run "apply_trusted_only" {
  command = apply
  variables {
    bastion_enable_http = true
  }
}

run "disable_final_http" {
  command = plan
}

run "public_http_requires_vm_and_public_ip" {
  command = plan
  variables {
    bastion_http01_enabled = true
    admin_vm_public_ip     = false
  }
  expect_failures = [var.bastion_http01_enabled]
}

run "http_requires_managed_public_association" {
  command = plan
  variables {
    bastion_enable_http            = true
    manage_subnet_nsg_associations = false
  }
  expect_failures = [var.bastion_enable_http]
}
