locals {
  prerequisites = {
    schema_version  = 1
    cloud           = "azure"
    prefix          = var.prefix
    location        = local.resource_group.location
    subscription_id = var.azure_subscription_id
    tenant_id       = var.azure_tenant_id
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
      account_id      = module.storage.storage_account_id
      blob_endpoint   = module.storage.primary_blob_endpoint
      container_name  = module.storage.container_name
      file_share_name = module.storage.file_share_name
    }
    dns = {
      public_zone_id      = module.dns.public_zone_id
      public_name_servers = module.dns.public_zone_name_servers
      private_zone_ids    = module.dns.private_zone_ids
    }
    identity = {
      client_id                   = module.identity.client_id
      service_principal_object_id = module.identity.service_principal_object_id
    }
    admin = {
      vm_private_ip = module.admin.admin_vm_private_ip
      vm_public_ip  = module.admin.admin_vm_public_ip
      bastion_fqdn  = module.admin.azure_bastion_fqdn
    }
  }
}

resource "local_file" "csk_prereqs" {
  count = var.write_csk_prereqs_json ? 1 : 0

  filename        = "${var.artifact_directory}/${var.prefix}-csk-prereqs.json"
  content         = jsonencode(local.prerequisites)
  file_permission = "0600"
}

resource "local_file" "cost_report" {
  count = var.write_cost_report ? 1 : 0

  filename = "${var.artifact_directory}/${var.prefix}-cost-assumptions.txt"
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
  - Public DNS zone: ${var.create_public_dns_zone ? "enabled (zone and query charges)" : "disabled"}
  - Private DNS zones: ${var.create_private_dns_zones ? "enabled (${length(var.private_dns_zone_names)} zones; zone and query charges)" : "disabled"}

  This is an assumptions report, not a quote. Azure retail prices vary by region,
  currency, agreement, redundancy, usage, and date. Review the generated plan in
  the Azure Pricing Calculator before production approval.
  EOT

  file_permission = "0600"
}
