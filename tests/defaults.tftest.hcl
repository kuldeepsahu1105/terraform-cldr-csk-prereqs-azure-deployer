mock_provider "azurerm" {
  mock_data "azurerm_subnet" {
    defaults = {
      network_security_group_id = ""
    }
  }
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
mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = {
      zone_id      = "Z123456"
      name         = "example.com."
      private_zone = false
    }
  }
}

variables {
  admin_ssh_public_key           = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFXvYtHqlCP+JZDOm4XYxCso0lz8V1cShlNnmzLVF6qA test"
  admin_source_cidrs             = ["192.0.2.1/32"]
  base_dns_domain                = "example.com"
  parent_dns_zone_name           = "example.com"
  parent_dns_resource_group_name = "parent-rg"
  delegation_record_name         = "test"
  route53_access_key_id          = "test-access-key"
  route53_secret_access_key      = "test-secret-key"
}

run "azure_cli_auth_requires_no_app_credentials" {
  command = plan

  variables {
    prefix = "test"
  }

  assert {
    condition     = output.azure_authentication_mode == "azure_cli"
    error_message = "Azure CLI authentication must be the default."
  }

  assert {
    condition = (
      output.azure_subscription_id == "11111111-1111-1111-1111-111111111111" &&
      output.azure_tenant_id == "11111111-1111-1111-1111-111111111111"
    )
    error_message = "Azure CLI mode must discover subscription and tenant IDs from the provider session."
  }

  assert {
    condition = (
      length(output.private_subnet_ids) == 2 &&
      length(output.public_subnet_ids) == 1 &&
      output.nat_gateway_enabled &&
      output.resource_names.network.public_nsg == "test-awc-public-nsg" &&
      output.resource_names.network.nat_gateway == "test-awc-nat" &&
      output.storage_container_name == "test-ccf-artifacts" &&
      output.storage_nfs_file_share_name == "test-ccf-data" &&
      output.admin_vm_bootstrap_enabled &&
      output.admin_vm_dns_toolkit_enabled &&
      output.public_dns_zone_name == "test.example.com" &&
      contains(keys(output.private_dns_zone_ids), "test.example.com") &&
      output.resource_names.dns.public_zone == "test.example.com" &&
      contains(keys(output.resource_names.dns.private_vnet_links), "test.example.com") &&
      contains(keys(local.dns_private_zone_scopes), "managed:test.example.com") &&
      contains(keys(local.dns_public_zone_scopes), "managed:test.example.com") &&
      data.aws_route53_zone.parent[0].name == "example.com" &&
      length(aws_route53_record.delegation) == 1 &&
      aws_route53_record.delegation[0].name == "test.example.com" &&
      !aws_route53_record.delegation[0].allow_overwrite
    )
    error_message = "The default deployment must include networking, storage, a bootstrapped admin VM and VNet-linked application DNS zones."
  }
}

run "route53_credentials_are_required" {
  command = plan
  variables {
    prefix                    = "test"
    route53_access_key_id     = ""
    route53_secret_access_key = ""
  }
  expect_failures = [var.route53_access_key_id, var.route53_secret_access_key]
}

run "parent_zone_name_is_required" {
  command = plan
  variables {
    prefix               = "test"
    parent_dns_zone_name = ""
  }
  expect_failures = [var.parent_dns_zone_name]
}

run "route53_rejects_unrelated_parent" {
  command = plan
  variables {
    prefix               = "test"
    public_dns_zone_name = "test.other.example"
  }
  expect_failures = [aws_route53_record.delegation]
}

run "azure_parent_delegation_is_available" {
  command = plan
  variables {
    prefix                    = "test"
    parent_dns_provider       = "azure"
    route53_access_key_id     = ""
    route53_secret_access_key = ""
  }
  assert {
    condition     = length(aws_route53_record.delegation) == 0 && output.resource_names.dns.delegation_name == "test"
    error_message = "Azure delegation must remain available without AWS credentials."
  }
}

run "service_principal_auth_remains_available" {
  command = plan

  variables {
    prefix                    = "test"
    azure_authentication_mode = "service_principal"
    azure_subscription_id     = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id           = "11111111-1111-1111-1111-111111111111"
    azure_client_id           = "11111111-1111-1111-1111-111111111111"
  }

  assert {
    condition     = output.azure_authentication_mode == "service_principal"
    error_message = "Service-principal authentication must remain selectable."
  }
}

run "full_defaults_require_operator_inputs" {
  command = plan

  variables {
    prefix                   = "test"
    admin_ssh_public_key     = ""
    admin_source_cidrs       = []
    public_dns_zone_name     = ""
    private_dns_zone_names   = []
    create_public_dns_zone   = true
    create_private_dns_zones = true
    base_dns_domain          = ""
  }

  expect_failures = [
    var.admin_source_cidrs,
    var.base_dns_domain,
  ]
}

run "application_dns_can_be_enabled" {
  command = plan

  variables {
    prefix                   = "test"
    create_public_dns_zone   = true
    public_dns_zone_name     = "test.example.com"
    create_private_dns_zones = true
    private_dns_zone_names   = ["test.example.com"]
    base_dns_domain          = ""
  }

  assert {
    condition     = contains(keys(output.private_dns_zone_ids), "test.example.com") && output.public_dns_zone_name == "test.example.com"
    error_message = "Explicitly enabled application DNS must create the requested private zone."
  }
}

run "legacy_zone_names_remain_explicitly_configurable" {
  command = plan

  variables {
    prefix                 = "test"
    base_dns_domain        = ""
    public_dns_zone_name   = "ccfazure.test.example.com"
    private_dns_zone_names = ["ccfazure.test.example.com"]
    delegation_record_name = "ccfazure.test"
  }

  assert {
    condition = (
      output.public_dns_zone_name == "ccfazure.test.example.com" &&
      contains(keys(output.private_dns_zone_ids), "ccfazure.test.example.com")
    )
    error_message = "Explicit legacy zone names must remain unchanged."
  }
}

run "dns_flags_are_independent" {
  command = plan

  variables {
    prefix                       = "test"
    create_public_dns_zone       = false
    create_parent_dns_delegation = false
    create_private_dns_zones     = true
  }

  assert {
    condition = (
      output.public_dns_zone_name == null &&
      output.public_dns_zone_id == null &&
      length(output.public_dns_name_servers) == 0 &&
      contains(keys(output.private_dns_zone_ids), "test.example.com") &&
      length(local.dns_public_zone_scopes) == 0
    )
    error_message = "Disabling public DNS must leave the derived private zone and its permissions intact."
  }
}

run "public_dns_works_without_private_dns" {
  command = plan

  variables {
    prefix                   = "test"
    create_private_dns_zones = false
  }

  assert {
    condition = (
      output.public_dns_zone_name == "test.example.com" &&
      length(output.private_dns_zone_ids) == 0 &&
      length(local.dns_private_zone_scopes) == 0
    )
    error_message = "Disabling private DNS must leave the derived public zone and its permissions intact."
  }
}

run "invalid_base_domain_is_rejected" {
  command = plan
  variables {
    prefix                       = "test"
    base_dns_domain              = "invalid..example"
    create_parent_dns_delegation = false
  }
  expect_failures = [var.base_dns_domain]
}

run "derived_zone_name_accepts_maximum_length" {
  command = plan
  variables {
    prefix                       = "test"
    base_dns_domain              = join(".", [for n in [63, 63, 63, 56] : join("", [for i in range(n) : "a"])])
    create_parent_dns_delegation = false
  }
  assert {
    condition     = length(output.public_dns_zone_name) == 253 && contains(keys(output.private_dns_zone_ids), output.public_dns_zone_name)
    error_message = "A 253-character derived zone name must be accepted for both zones."
  }
}

run "derived_zone_name_rejects_excess_length" {
  command = plan
  variables {
    prefix                       = "test"
    base_dns_domain              = join(".", [for n in [63, 63, 63, 57] : join("", [for i in range(n) : "a"])])
    create_parent_dns_delegation = false
  }
  expect_failures = [var.base_dns_domain]
}

run "invalid_public_ingress_cidr_is_rejected" {
  command = plan
  variables {
    prefix               = "test"
    public_ingress_cidrs = ["not-a-cidr"]
  }
  expect_failures = [var.public_ingress_cidrs]
}

run "unrestricted_ipv4_public_ingress_is_rejected" {
  command = plan
  variables {
    prefix               = "test"
    public_ingress_cidrs = ["192.0.2.0/24", "0.0.0.0/0"]
  }
  expect_failures = [var.public_ingress_cidrs]
}

run "unrestricted_ipv4_admin_source_is_rejected" {
  command = plan
  variables {
    prefix             = "test"
    admin_source_cidrs = ["192.0.2.1/32", "203.0.113.1/0"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "unrestricted_ipv6_public_ingress_is_rejected" {
  command = plan
  variables {
    prefix               = "test"
    public_ingress_cidrs = ["::/0"]
  }
  expect_failures = [var.public_ingress_cidrs]
}

run "unrestricted_ipv6_admin_source_is_rejected" {
  command = plan
  variables {
    prefix             = "test"
    admin_source_cidrs = ["2001:db8::1/0"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "unrestricted_ipv6_private_rule_is_rejected" {
  command = plan
  variables {
    prefix = "test"
    private_inbound_rules = [{
      name                    = "test"
      priority                = 200
      destination_port_ranges = ["443"]
      source_address_prefixes = ["VirtualNetwork", "::/0"]
    }]
  }
  expect_failures = [var.private_inbound_rules]
}

run "unrestricted_ipv4_private_rule_is_rejected" {
  command = plan
  variables {
    prefix = "test"
    private_inbound_rules = [{
      name                    = "test"
      priority                = 200
      destination_port_ranges = ["443"]
      source_address_prefixes = ["VirtualNetwork", "0.0.0.0/0"]
    }]
  }
  expect_failures = [var.private_inbound_rules]
}

run "unrestricted_private_deny_rules_are_allowed" {
  command = plan
  variables {
    prefix = "test"
    private_inbound_rules = [
      {
        name                    = "deny-ipv4"
        priority                = 200
        access                  = "Deny"
        destination_port_ranges = ["80"]
        source_address_prefixes = ["0.0.0.0/0"]
      },
      {
        name                    = "deny-ipv6"
        priority                = 210
        access                  = "Deny"
        destination_port_ranges = ["80"]
        source_address_prefixes = ["::/0"]
      }
    ]
  }
}

run "restricted_inbound_sources_are_accepted" {
  command = plan
  variables {
    prefix               = "test"
    admin_source_cidrs   = ["192.0.2.0/24"]
    public_ingress_cidrs = ["198.51.100.0/24", "2001:db8::/32"]
    private_inbound_rules = [{
      name                       = "test"
      priority                   = 200
      destination_port_ranges    = ["443"]
      source_address_prefixes    = ["VirtualNetwork", "203.0.113.0/24"]
      destination_address_prefix = "0.0.0.0/0"
    }]
  }
}

run "public_ingress_requires_public_subnet" {
  command = plan
  variables {
    prefix                       = "test"
    public_ingress_cidrs         = ["192.0.2.0/24"]
    public_subnets               = {}
    create_admin_vm              = false
    admin_vm_public_ip           = false
    bootstrap_admin_vm           = false
    install_admin_vm_dns_toolkit = false
  }
  expect_failures = [var.public_ingress_cidrs]
}

run "admin_key_is_generated_by_default" {
  command = plan

  variables {
    prefix               = "test"
    admin_ssh_public_key = ""
  }

  assert {
    condition = (
      length(tls_private_key.admin) == 1 &&
      length(local_sensitive_file.admin_ssh_key) == 1 &&
      tls_private_key.admin[0].algorithm == "RSA" &&
      tls_private_key.admin[0].rsa_bits == 4096 &&
      local_sensitive_file.admin_ssh_key[0].file_permission == "0600" &&
      output.admin_ssh_key_file == "./test-azure-bastion-ssh-key.pem" &&
      local.prerequisites.admin.ssh_key_file == output.admin_ssh_key_file &&
      local.azure_credential_bundle.admin.ssh_key_file == output.admin_ssh_key_file
    )
    error_message = "The generated SSH key must be included by path in both handoffs."
  }
}

run "existing_admin_key_is_preserved" {
  command = plan

  variables {
    prefix = "test"
  }

  assert {
    condition = (
      length(tls_private_key.admin) == 0 &&
      length(local_sensitive_file.admin_ssh_key) == 0 &&
      output.admin_ssh_key_file == null &&
      output.admin_ssh_login_command == null
    )
    error_message = "A supplied public key must not generate or overwrite a private key."
  }
}

run "full_defaults_can_be_disabled" {
  command = plan

  variables {
    prefix                       = "test"
    public_subnets               = {}
    enable_nat_gateway           = false
    create_admin_vm              = false
    admin_vm_public_ip           = false
    bootstrap_admin_vm           = false
    install_admin_vm_dns_toolkit = false
    create_storage_account       = false
    create_nfs_file_share        = false
    create_public_dns_zone       = false
    create_parent_dns_delegation = false
    create_private_dns_zones     = false
    admin_ssh_public_key         = ""
    admin_source_cidrs           = []
    public_dns_zone_name         = ""
    private_dns_zone_names       = []
    base_dns_domain              = ""
  }

  assert {
    condition = (
      length(output.public_subnet_ids) == 0 &&
      !output.nat_gateway_enabled &&
      output.storage_account_id == null &&
      output.storage_nfs_file_share_name == null &&
      output.public_dns_zone_id == null &&
      output.public_dns_zone_name == null &&
      length(output.private_dns_zone_ids) == 0 &&
      length(output.resource_names.dns.private_vnet_links) == 0 &&
      !output.admin_vm_bootstrap_enabled
    )
    error_message = "The expanded defaults must remain explicitly optional."
  }
}

run "credential_handoff_defaults_enabled" {
  command = plan

  variables {
    prefix                = "test"
    azure_subscription_id = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id       = "11111111-1111-1111-1111-111111111111"
    azure_client_id       = "11111111-1111-1111-1111-111111111111"
  }

  assert {
    condition     = output.azure_credentials_bundle_enabled
    error_message = "The Azure credential bundle must be enabled by default."
  }

  assert {
    condition     = output.credential_bundle_status == "enabled"
    error_message = "Default credential bundle status must be enabled."
  }

  assert {
    condition = (
      length(output.workload_identity_role_assignments) == 2 &&
      output.workload_identity_role_assignments[0].name == "Contributor" &&
      output.workload_identity_role_assignments[0].scope == "/subscriptions/11111111-1111-1111-1111-111111111111" &&
      output.workload_identity_role_assignments[1].name == "Storage Blob Data Contributor" &&
      output.workload_identity_role_assignments[1].scope == "/subscriptions/11111111-1111-1111-1111-111111111111"
    )
    error_message = "Default workload identity must receive Contributor and Storage Blob Data Contributor at subscription scope."
  }

  assert {
    condition = (
      azurerm_resource_group.this[0].name == "test-awc-prereqs-rg" &&
      output.resource_names.resource_group == "test-awc-prereqs-rg" &&
      output.resource_names.network.vnet == "test-awc-vnet" &&
      output.resource_names.network.private_subnets["private-1"] == "test-awc-private-1-snet" &&
      output.resource_names.network.private_subnets["private-2"] == "test-awc-private-2-snet" &&
      output.resource_names.network.private_nsg == "test-awc-private-nsg" &&
      output.resource_names.storage.storage_account == "test38c6cbd2" &&
      output.resource_names.storage.blob_container == "test-ccf-artifacts" &&
      output.resource_names.storage.file_share == "test-ccf-data" &&
      output.resource_names.identity.application_display_name == "test-csk-workload" &&
      output.resource_names.identity.secret_display_name == "test-terraform-managed" &&
      output.resource_names.artifacts.prerequisites_json == "./test-csk-prereqs.json" &&
      output.resource_names.artifacts.cost_report == "./test-cost-assumptions.txt" &&
      output.resource_names.artifacts.credentials == "./test-azure-credentials.json"
    )
    error_message = "Default resource and artifact names must derive deterministically from prefix."
  }

  assert {
    condition     = output.workload_identity_graph_propagation_delay == "30s"
    error_message = "Default workload identity must use the documented 30-second Graph propagation delay."
  }

  assert {
    condition = (
      length(output.workload_identity_owner_object_ids) == 1 &&
      output.workload_identity_owner_object_ids[0] == "33333333-3333-3333-3333-333333333333"
    )
    error_message = "The authenticated AzureAD principal must own the workload application."
  }
}

run "credential_handoff_can_be_disabled" {
  command = plan

  variables {
    prefix                          = "test"
    azure_subscription_id           = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id                 = "11111111-1111-1111-1111-111111111111"
    azure_client_id                 = "11111111-1111-1111-1111-111111111111"
    create_workload_identity        = false
    create_workload_identity_secret = false
    write_local_azure_credentials   = false
  }

  assert {
    condition     = !output.azure_credentials_bundle_enabled
    error_message = "Users must be able to disable the local credential bundle."
  }

  assert {
    condition     = output.credential_bundle_status == "disabled"
    error_message = "Opt-out credential bundle status must be disabled."
  }
}

run "workload_identity_roles_can_be_empty" {
  command = plan

  variables {
    prefix                       = "test"
    azure_subscription_id        = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id              = "11111111-1111-1111-1111-111111111111"
    azure_client_id              = "11111111-1111-1111-1111-111111111111"
    workload_identity_role_names = []
  }

  assert {
    condition     = length(output.workload_identity_role_assignments) == 0
    error_message = "An explicit empty role set must create no role assignments."
  }
}

run "workload_identity_roles_support_narrow_scope" {
  command = plan

  variables {
    prefix                       = "test"
    azure_subscription_id        = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id              = "11111111-1111-1111-1111-111111111111"
    azure_client_id              = "11111111-1111-1111-1111-111111111111"
    workload_identity_role_names = ["Contributor"]
    workload_identity_scope      = "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/csk-test"
  }

  assert {
    condition = (
      length(output.workload_identity_role_assignments) == 1 &&
      output.workload_identity_role_assignments[0].name == "Contributor" &&
      output.workload_identity_role_assignments[0].scope == "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/csk-test"
    )
    error_message = "Explicit roles and narrower scopes must be preserved."
  }
}

run "explicit_name_overrides_are_preserved" {
  command = plan

  variables {
    prefix                                = "test"
    azure_subscription_id                 = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id                       = "11111111-1111-1111-1111-111111111111"
    azure_client_id                       = "11111111-1111-1111-1111-111111111111"
    resource_group_name                   = "test-awc-rg"
    vnet_name                             = "shared-vnet"
    storage_account_name                  = "customstorage123"
    blob_container_name                   = "custom-container"
    file_share_name                       = "custom-share"
    workload_identity_display_name        = "custom-workload"
    workload_identity_secret_display_name = "custom-secret"
    nfs_private_endpoint_subnet_key       = "batch"
    private_subnets = {
      workers = {
        name             = "custom-workers-snet"
        address_prefixes = ["10.42.10.0/24"]
      }
      batch = {
        address_prefixes = ["10.42.11.0/24"]
      }
    }
  }

  assert {
    condition = (
      azurerm_resource_group.this[0].name == "test-awc-rg" &&
      output.resource_names.resource_group == "test-awc-rg" &&
      output.resource_names.network.vnet == "shared-vnet" &&
      output.resource_names.network.private_subnets["workers"] == "custom-workers-snet" &&
      output.resource_names.storage.storage_account == "customstorage123" &&
      output.resource_names.storage.blob_container == "custom-container" &&
      output.resource_names.storage.file_share == "custom-share" &&
      output.resource_names.identity.application_display_name == "custom-workload" &&
      output.resource_names.identity.secret_display_name == "custom-secret"
    )
    error_message = "Explicit naming overrides must be preserved."
  }
}

run "file_share_resource_group_is_null_when_disabled" {
  command = plan

  variables {
    prefix                 = "test"
    create_storage_account = false
    create_file_share      = true
  }

  assert {
    condition = (
      output.storage_file_share_resource_group_name == null &&
      local.prerequisites.storage.file_share_resource_group_name == null
    )
    error_message = "The file share resource group must be null when no storage account and share are created."
  }
}

run "file_share_resource_group_is_null_when_only_storage_is_enabled" {
  command = plan

  variables {
    prefix                 = "test"
    create_storage_account = true
  }

  assert {
    condition = (
      output.storage_file_share_resource_group_name == null &&
      local.prerequisites.storage.file_share_resource_group_name == null
    )
    error_message = "The file share resource group must be null when the share is disabled."
  }
}

run "file_share_resource_group_uses_created_group" {
  command = plan

  variables {
    prefix                 = "test"
    create_storage_account = true
    create_file_share      = true
    file_share_name        = "custom-share"
  }

  assert {
    condition = (
      output.storage_file_share_name == "custom-share" &&
      output.storage_file_share_resource_group_name == "test-awc-prereqs-rg" &&
      local.prerequisites.storage.file_share_resource_group_name == "test-awc-prereqs-rg"
    )
    error_message = "The file share handoff must include its created storage account's resource group."
  }
}

run "file_share_resource_group_uses_existing_group" {
  command = plan

  variables {
    prefix                 = "test"
    create_resource_group  = false
    resource_group_name    = "shared-rg"
    create_storage_account = true
    create_file_share      = true
  }

  assert {
    condition = (
      output.storage_file_share_resource_group_name == "shared-rg" &&
      local.prerequisites.storage.file_share_resource_group_name == "shared-rg"
    )
    error_message = "The file share handoff must preserve the reused resource group name."
  }
}

run "ccf_nfs_share_creates_private_storage_handoff" {
  command = plan

  variables {
    prefix                = "test"
    create_nfs_file_share = true
  }

  assert {
    condition = (
      output.storage_nfs_file_share_name == "test-ccf-data" &&
      output.storage_nfs_file_share_resource_group_name == "test-awc-prereqs-rg" &&
      output.resource_names.storage.nfs_storage_account == "testnfs38c6cbd2" &&
      local.prerequisites.storage.nfs_file_share_name == "test-ccf-data" &&
      local.prerequisites.storage.nfs_file_share_resource_group_name == "test-awc-prereqs-rg"
    )
    error_message = "The CCF NFS feature must create and report the dedicated private FileStorage share."
  }
}

run "ccf_nfs_share_requires_a_private_endpoint_subnet" {
  command = plan

  variables {
    prefix                          = "test"
    create_nfs_file_share           = true
    nfs_private_endpoint_subnet_key = "missing"
  }

  expect_failures = [var.nfs_private_endpoint_subnet_key]
}

run "invalid_prefix_is_rejected" {
  command = plan

  variables {
    prefix                = "BAD_PREFIX"
    azure_subscription_id = "11111111-1111-1111-1111-111111111111"
    azure_tenant_id       = "11111111-1111-1111-1111-111111111111"
    azure_client_id       = "11111111-1111-1111-1111-111111111111"
  }

  expect_failures = [var.prefix]
}

run "graph_propagation_delay_can_be_overridden" {
  command = plan

  variables {
    prefix                                    = "test"
    workload_identity_graph_propagation_delay = "1m"
  }

  assert {
    condition     = output.workload_identity_graph_propagation_delay == "1m"
    error_message = "Graph propagation delay override must be preserved."
  }
}

run "admin_vm_bootstrap_can_be_disabled" {
  command = plan

  variables {
    prefix                       = "test"
    bootstrap_admin_vm           = false
    install_admin_vm_dns_toolkit = false
  }

  assert {
    condition     = !output.admin_vm_bootstrap_enabled
    error_message = "Admin VM bootstrap must remain optional."
  }
}

run "admin_vm_bootstrap_can_be_enabled" {
  command = plan

  variables {
    prefix               = "test"
    create_admin_vm      = true
    bootstrap_admin_vm   = true
    admin_ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFXvYtHqlCP+JZDOm4XYxCso0lz8V1cShlNnmzLVF6qA test"
  }

  assert {
    condition     = output.admin_vm_bootstrap_enabled
    error_message = "The opt-in admin VM bootstrap must be reflected in outputs."
  }
}

run "admin_vm_bootstrap_requires_admin_vm" {
  command = plan

  variables {
    prefix             = "test"
    create_admin_vm    = false
    bootstrap_admin_vm = true
  }

  expect_failures = [var.bootstrap_admin_vm]
}

run "admin_vm_dns_toolkit_can_be_disabled" {
  command = plan

  variables {
    prefix                       = "test"
    install_admin_vm_dns_toolkit = false
  }

  assert {
    condition     = !output.admin_vm_dns_toolkit_enabled
    error_message = "The Azure DNS toolkit must remain optional."
  }
}

run "admin_vm_dns_toolkit_is_bundled_with_bootstrap" {
  command = plan

  variables {
    prefix                       = "test"
    create_admin_vm              = true
    bootstrap_admin_vm           = true
    install_admin_vm_dns_toolkit = true
    admin_ssh_public_key         = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFXvYtHqlCP+JZDOm4XYxCso0lz8V1cShlNnmzLVF6qA test"
  }

  assert {
    condition     = output.admin_vm_dns_toolkit_enabled
    error_message = "The opt-in Azure DNS toolkit must be enabled on the admin VM."
  }
}

run "admin_vm_dns_toolkit_requires_bootstrap" {
  command = plan

  variables {
    prefix                       = "test"
    bootstrap_admin_vm           = false
    install_admin_vm_dns_toolkit = true
  }

  expect_failures = [var.install_admin_vm_dns_toolkit]
}

run "dns_zone_scopes_must_match_subscription" {
  command = plan

  variables {
    prefix = "test"
    dns_public_zone_resource_ids = [
      "/subscriptions/22222222-2222-2222-2222-222222222222/resourceGroups/dns-rg/providers/Microsoft.Network/dnsZones/example.com"
    ]
  }

  expect_failures = [
    azurerm_role_definition.dns_public_a_record_operator["public"]
  ]
}

run "additional_application_owners_are_deduplicated" {
  command = plan

  variables {
    prefix = "test"
    workload_identity_additional_owner_object_ids = [
      "33333333-3333-3333-3333-333333333333",
      "44444444-4444-4444-4444-444444444444"
    ]
  }

  assert {
    condition = (
      length(output.workload_identity_owner_object_ids) == 2 &&
      output.workload_identity_owner_object_ids[0] == "33333333-3333-3333-3333-333333333333" &&
      output.workload_identity_owner_object_ids[1] == "44444444-4444-4444-4444-444444444444"
    )
    error_message = "Additional owners must be preserved while the authenticated owner is included exactly once."
  }
}

run "zero_uuid_placeholders_are_rejected" {
  command = plan

  variables {
    prefix                = "test"
    azure_subscription_id = "00000000-0000-0000-0000-000000000000"
    azure_tenant_id       = "00000000-0000-0000-0000-000000000000"
    azure_client_id       = "00000000-0000-0000-0000-000000000000"
  }

  expect_failures = [
    var.azure_subscription_id,
    var.azure_tenant_id,
    var.azure_client_id
  ]
}
