mock_provider "azurerm" {}

mock_provider "azuread" {}

mock_provider "local" {}

mock_provider "time" {}

run "credential_handoff_defaults_enabled" {
  command = plan

  variables {
    prefix                = "test"
    azure_subscription_id = "00000000-0000-0000-0000-000000000000"
    azure_tenant_id       = "00000000-0000-0000-0000-000000000000"
    azure_client_id       = "00000000-0000-0000-0000-000000000000"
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
    condition     = length(output.workload_identity_role_assignments) == 0
    error_message = "Default workload identity must not silently receive Azure RBAC roles."
  }
}

run "credential_handoff_can_be_disabled" {
  command = plan

  variables {
    prefix                          = "test"
    azure_subscription_id           = "00000000-0000-0000-0000-000000000000"
    azure_tenant_id                 = "00000000-0000-0000-0000-000000000000"
    azure_client_id                 = "00000000-0000-0000-0000-000000000000"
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
