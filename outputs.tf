output "resource_group_name" {
  description = "Resource group containing the prerequisites."
  value       = local.resource_group.name
}

output "azure_authentication_mode" {
  description = "Configured Azure provider authentication mode."
  value       = var.azure_authentication_mode
}

output "azure_subscription_id" {
  description = "Effective Azure subscription ID."
  value       = local.effective_subscription_id
}

output "azure_tenant_id" {
  description = "Effective Microsoft Entra tenant ID."
  value       = local.effective_tenant_id
}

output "resource_group_id" {
  description = "Resource group ID."
  value       = local.resource_group.id
}

output "vnet_id" {
  description = "Created or reused VNet ID."
  value       = module.network.vnet_id
}

output "private_subnet_ids" {
  description = "Private subnet IDs keyed by input key."
  value       = module.network.private_subnet_ids
}

output "public_subnet_ids" {
  description = "Public subnet IDs keyed by input key."
  value       = module.network.public_subnet_ids
}

output "private_nsg_id" {
  description = "Private subnet NSG ID."
  value       = module.network.private_nsg_id
}

output "nat_gateway_enabled" {
  description = "Whether Azure NAT Gateway egress is enabled."
  value       = var.enable_nat_gateway
}

output "storage_account_id" {
  description = "Managed storage account ID, or null."
  value       = module.storage.storage_account_id
}

output "storage_blob_endpoint" {
  description = "Managed storage blob endpoint, or null."
  value       = module.storage.primary_blob_endpoint
}

output "storage_container_name" {
  description = "Managed blob container name, or null."
  value       = module.storage.container_name
}

output "storage_file_share_name" {
  description = "Managed Azure Files share name, or null."
  value       = module.storage.file_share_name
}

output "storage_file_share_resource_group_name" {
  description = "Resource group containing the managed Azure Files share, or null."
  value       = module.storage.file_share_resource_group_name
}

output "storage_nfs_account_id" {
  description = "Dedicated Premium FileStorage account ID for the NFS share, or null."
  value       = module.storage.nfs_storage_account_id
}

output "storage_nfs_file_share_name" {
  description = "Managed NFS Azure Files share name, or null."
  value       = module.storage.nfs_file_share_name
}

output "storage_nfs_file_share_resource_group_name" {
  description = "Resource group containing the dedicated NFS share, or null."
  value       = module.storage.nfs_file_share_resource_group_name
}

output "storage_nfs_private_endpoint_id" {
  description = "Private endpoint ID for the NFS storage account, or null."
  value       = module.storage.nfs_private_endpoint_id
}

output "storage_nfs_private_dns_zone_id" {
  description = "Private DNS zone ID used for the NFS storage endpoint, or null."
  value       = module.storage.nfs_private_dns_zone_id
}

output "private_dns_zone_ids" {
  description = "Private DNS zone IDs keyed by zone name."
  value       = module.dns.private_zone_ids
}

output "public_dns_zone_id" {
  description = "Public DNS zone ID, or null."
  value       = module.dns.public_zone_id
}

output "public_dns_zone_name" {
  description = "Public DNS zone name, or null when disabled."
  value       = var.create_public_dns_zone ? local.public_dns_zone_name : null
}

output "public_dns_name_servers" {
  description = "Public DNS zone authoritative name servers."
  value       = module.dns.public_zone_name_servers
}

output "workload_identity_client_id" {
  description = "Created workload application/client ID, or null."
  value       = module.identity.client_id
}

output "workload_identity_object_id" {
  description = "Created workload service principal object ID, or null."
  value       = module.identity.service_principal_object_id
}

output "workload_identity_owner_object_ids" {
  description = "Effective Entra application owner object IDs, including the authenticated deployer principal."
  value       = module.identity.owner_object_ids
}

output "workload_identity_client_secret" {
  description = "Created workload identity secret when no local credential bundle is requested. Null when the bundle is enabled."
  value       = var.write_local_azure_credentials ? null : module.identity.client_secret
  sensitive   = true
}

output "workload_identity_role_assignments" {
  description = "Assigned workload identity role names and scopes."
  value       = local.workload_role_assignments
}

output "workload_identity_graph_propagation_delay" {
  description = "Configured delay between Entra application and service-principal creation."
  value       = module.identity.graph_propagation_delay
}

output "azure_credentials_bundle_enabled" {
  description = "Whether the sensitive local Azure credential bundle was requested."
  value       = var.write_local_azure_credentials
}

output "credential_bundle_status" {
  description = "Non-sensitive local credential bundle status."
  value       = var.write_local_azure_credentials ? "enabled" : "disabled"
}

output "azure_credentials_file" {
  description = "Sensitive local path to the generated Azure credential bundle, or null."
  value       = var.write_local_azure_credentials ? local_sensitive_file.azure_credentials[0].filename : null
  sensitive   = true
}

output "credential_bundle_file" {
  description = "Provider-neutral alias for the sensitive local credential bundle path."
  value       = var.write_local_azure_credentials ? local_sensitive_file.azure_credentials[0].filename : null
  sensitive   = true
}

output "admin_vm_private_ip" {
  description = "Admin VM private IP, or null."
  value       = module.admin.admin_vm_private_ip
}

output "admin_vm_public_ip" {
  description = "Admin VM public IP, or null."
  value       = module.admin.admin_vm_public_ip
}

output "admin_ssh_key_file" {
  description = "Generated admin SSH private key path, or null when an existing public key is supplied."
  value       = var.create_admin_vm && var.admin_ssh_public_key == "" ? local_sensitive_file.admin_ssh_key[0].filename : null
}

output "admin_ssh_login_command" {
  description = "SSH command for the public admin VM using its generated key, or null when unavailable."
  value = var.create_admin_vm && var.admin_vm_public_ip && var.admin_ssh_public_key == "" ? format(
    "ssh -i %s %s@%s", local_sensitive_file.admin_ssh_key[0].filename, var.admin_username, module.admin.admin_vm_public_ip
  ) : null
}

output "admin_vm_bootstrap_enabled" {
  description = "Whether the admin VM bootstrap and readiness check are configured."
  value       = module.admin.admin_vm_bootstrap_enabled
}

output "admin_vm_dns_toolkit_enabled" {
  description = "Whether the local Azure DNS/Caddy toolkit is installed on the admin VM."
  value       = module.admin.admin_vm_dns_toolkit_enabled
}

output "azure_bastion_fqdn" {
  description = "Azure Bastion DNS name, or null."
  value       = module.admin.azure_bastion_fqdn
}

output "csk_prereqs_json_file" {
  description = "Path to the generated non-secret prerequisites JSON."
  value       = var.write_csk_prereqs_json ? local_file.csk_prereqs[0].filename : null
}

output "cost_report_file" {
  description = "Path to the generated cost and assumptions report."
  value       = var.write_cost_report ? local_file.cost_report[0].filename : null
}

output "hosted_ccf_registration_status" {
  description = "Hosted CCF registration interface status. Never contains credentials."
  value       = module.hosted_ccf_registration.status
}

output "resource_names" {
  description = "Deterministic prefix-derived names used by created Azure resources and local artifacts."
  value = {
    resource_group = local.resource_group_name
    network        = module.network.resource_names
    admin          = module.admin.resource_names
    storage        = module.storage.resource_names
    dns            = module.dns.resource_names
    identity       = module.identity.resource_names
    artifacts = {
      prerequisites_json = local.prerequisites_filename
      cost_report        = local.cost_report_filename
      credentials        = local.credentials_filename
    }
  }
}
