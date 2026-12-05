mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "11111111-1111-1111-1111-111111111111"
      tenant_id       = "11111111-1111-1111-1111-111111111111"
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
mock_provider "local" {}
mock_provider "time" {}
mock_provider "tls" {}

variables {
  prefix                       = "test"
  admin_ssh_public_key         = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFXvYtHqlCP+JZDOm4XYxCso0lz8V1cShlNnmzLVF6qA test"
  base_dns_domain              = "example.com"
  create_parent_dns_delegation = false
}

run "disabled_delegation_needs_no_aws_credentials" {
  command = plan
  assert {
    condition     = length(aws_route53_record.delegation) == 0
    error_message = "Disabled delegation must not create a Route 53 record."
  }
}

run "azure_parent_needs_no_aws_credentials" {
  command = plan
  variables {
    create_parent_dns_delegation   = true
    parent_dns_provider            = "azure"
    parent_dns_zone_name           = "example.com"
    parent_dns_resource_group_name = "parent-rg"
    delegation_record_name         = "test"
  }
  assert {
    condition     = length(aws_route53_record.delegation) == 0 && output.resource_names.dns.delegation_name == "test"
    error_message = "Azure delegation must not require AWS credentials."
  }
}
