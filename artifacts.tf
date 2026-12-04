locals {
  workload_role_scope = var.workload_identity_scope != "" ? var.workload_identity_scope : "/subscriptions/${local.effective_subscription_id}"
  workload_role_assignments = var.create_workload_identity ? [
    for role_name in sort(tolist(var.workload_identity_role_names)) : {
      name  = role_name
      scope = local.workload_role_scope
    }
  ] : []
  prerequisites_filename = "${var.artifact_directory}/${var.prefix}-csk-prereqs.json"
  cost_report_filename   = "${var.artifact_directory}/${var.prefix}-cost-assumptions.txt"
  credentials_filename   = "${var.artifact_directory}/${var.prefix}-azure-credentials.json"

  prerequisites = {
    schema_version  = 1
    cloud           = "azure"
    prefix          = var.prefix
    location        = local.resource_group.location
    subscription_id = local.effective_subscription_id
    tenant_id       = local.effective_tenant_id
    resource_group = {
      id   = local.resource_group.id
      name = local.resource_group.name
    }
    network = {
      vnet_id             = module.network.vnet_id
      private_subnet_ids  = module.network.private_subnet_ids
      public_subnet_ids   = module.network.public_subnet_ids
      private_nsg_id      = module.network.private_nsg_id
      nat_gateway_enabled = var.enable_nat_gateway
    }
    storage = {
      account_id                         = module.storage.storage_account_id
      blob_endpoint                      = module.storage.primary_blob_endpoint
      container_name                     = module.storage.container_name
      file_share_name                    = module.storage.file_share_name
      file_share_resource_group_name     = module.storage.file_share_resource_group_name
      nfs_account_id                     = module.storage.nfs_storage_account_id
      nfs_file_share_name                = module.storage.nfs_file_share_name
      nfs_file_share_resource_group_name = module.storage.nfs_file_share_resource_group_name
      nfs_private_endpoint_id            = module.storage.nfs_private_endpoint_id
      nfs_private_dns_zone_id            = module.storage.nfs_private_dns_zone_id
    }
    dns = {
      public_zone_id      = module.dns.public_zone_id
      public_zone_name    = var.create_public_dns_zone ? local.public_dns_zone_name : null
      public_name_servers = module.dns.public_zone_name_servers
      private_zone_ids    = module.dns.private_zone_ids
    }
    identity = {
      client_id                   = module.identity.client_id
      service_principal_object_id = module.identity.service_principal_object_id
      owner_object_ids            = module.identity.owner_object_ids
      role_assignments            = local.workload_role_assignments
    }
    admin = {
      vm_private_ip       = module.admin.admin_vm_private_ip
      vm_public_ip        = module.admin.admin_vm_public_ip
      bastion_fqdn        = module.admin.azure_bastion_fqdn
      bootstrap_enabled   = module.admin.admin_vm_bootstrap_enabled
      dns_toolkit_enabled = module.admin.admin_vm_dns_toolkit_enabled
      ssh_key_file        = var.create_admin_vm && var.admin_ssh_public_key == "" ? local_sensitive_file.admin_ssh_key[0].filename : null
      ssh_login_command = var.create_admin_vm && var.admin_vm_public_ip && var.admin_ssh_public_key == "" ? format(
        "ssh -i %s %s@%s", local_sensitive_file.admin_ssh_key[0].filename, var.admin_username, module.admin.admin_vm_public_ip
      ) : null
    }
  }

  azure_credential_bundle = {
    schema_version  = 1
    cloud           = "azure"
    provider        = "azurerm"
    tenant_id       = local.effective_tenant_id
    subscription_id = local.effective_subscription_id
    admin = {
      ssh_key_file = var.create_admin_vm && var.admin_ssh_public_key == "" ? local_sensitive_file.admin_ssh_key[0].filename : null
      ssh_login_command = var.create_admin_vm && var.admin_vm_public_ip && var.admin_ssh_public_key == "" ? format(
        "ssh -i %s %s@%s", local_sensitive_file.admin_ssh_key[0].filename, var.admin_username, module.admin.admin_vm_public_ip
      ) : null
    }
    identity = {
      client_id                = module.identity.client_id
      object_id                = module.identity.service_principal_object_id
      owner_object_ids         = module.identity.owner_object_ids
      client_secret            = module.identity.client_secret
      client_secret_expires_at = module.identity.client_secret_expiry
    }
    role_assignments = local.workload_role_assignments
    hosted_ccf = {
      base_url              = var.ccf_base_url
      domain                = var.ccf_domain
      cloud_credential_name = var.ccf_cloud_credential_name
      registration_mode     = var.hosted_ccf_mode
      registration_path     = var.ccf_registration_path
    }
    generated_by = "terraform-cldr-csk-prereqs-azure-deployer"
  }
}

resource "local_file" "csk_prereqs" {
  count = var.write_csk_prereqs_json ? 1 : 0

  filename        = local.prerequisites_filename
  content         = jsonencode(local.prerequisites)
  file_permission = "0600"
}

resource "local_file" "cost_report" {
  count = var.write_cost_report ? 1 : 0

  filename = local.cost_report_filename
  content  = <<-EOT
  Azure CSK/CCF/AWC prerequisites cost and assumptions
  ====================================================
  Prefix: ${var.prefix}
  Region: ${local.resource_group.location}

  Billable features selected:
  - NAT Gateway: ${var.enable_nat_gateway ? "enabled (gateway hours and processed data)" : "disabled"}
  - Azure Bastion: ${var.create_azure_bastion ? "enabled (hourly plus data processing)" : "disabled"}
  - Admin VM: ${var.create_admin_vm ? "enabled (${var.admin_vm_size}, OS disk, and optional public IP)" : "disabled"}
  - Storage account: ${var.create_storage_account ? "enabled (capacity, operations, and egress vary by use)" : "disabled"}
  - Premium NFS Azure Files: ${var.create_nfs_file_share ? "enabled (premium provisioned capacity, private endpoint, and DNS zone/link)" : "disabled"}
  - Public DNS zone: ${var.create_public_dns_zone ? "enabled (zone and query charges)" : "disabled"}
  - Private DNS zones: ${var.create_private_dns_zones ? "enabled (${length(local.private_dns_zone_names)} zones; zone and query charges)" : "disabled"}

  This is an assumptions report, not a quote. Azure retail prices vary by region,
  currency, agreement, redundancy, usage, and date. Review the generated plan in
  the Azure Pricing Calculator before production approval.
  EOT

  file_permission = "0600"
}

resource "local_sensitive_file" "azure_credentials" {
  count = var.write_local_azure_credentials ? 1 : 0

  filename        = local.credentials_filename
  content         = jsonencode(local.azure_credential_bundle)
  file_permission = "0600"
}
