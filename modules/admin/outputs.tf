output "admin_vm_private_ip" {
  value = var.create_admin_vm ? azurerm_network_interface.admin[0].private_ip_address : null
}

output "admin_vm_nic_id" {
  value = var.create_admin_vm ? azurerm_network_interface.admin[0].id : null
}

output "admin_vm_public_ip" {
  value = var.create_admin_vm && var.create_admin_public_ip ? azurerm_public_ip.admin[0].ip_address : null
}

output "admin_vm_bootstrap_enabled" {
  value = var.create_admin_vm && var.bootstrap_admin_vm
}

output "admin_vm_dns_toolkit_enabled" {
  value = var.create_admin_vm && var.bootstrap_admin_vm && var.install_admin_vm_dns_toolkit
}

output "vm_identity_principal_id" {
  value = var.create_admin_vm ? azurerm_linux_virtual_machine.admin[0].identity[0].principal_id : null
}

output "azure_bastion_fqdn" {
  value = var.create_azure_bastion ? azurerm_bastion_host.this[0].dns_name : null
}

output "resource_names" {
  value = {
    bastion           = "${var.prefix}-bastion"
    bastion_public_ip = "${var.prefix}-bastion-pip"
    admin_vm          = "${var.prefix}-admin-vm"
    admin_nic         = "${var.prefix}-admin-nic"
    admin_public_ip   = "${var.prefix}-admin-pip"
  }
}
