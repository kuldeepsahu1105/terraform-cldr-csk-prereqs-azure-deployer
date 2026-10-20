output "resource_group_name" {
  description = "Resource group containing the prerequisites."
  value       = local.resource_group.name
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

output "storage_account_id" {
  description = "Managed storage account ID, or null."
  value       = module.storage.storage_account_id
}

output "storage_blob_endpoint" {
  description = "Managed storage blob endpoint, or null."
  value       = module.storage.primary_blob_endpoint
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

output "workload_identity_client_secret" {
  description = "Created workload identity secret, if requested. Store it securely and rotate it."
  value       = module.identity.client_secret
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
