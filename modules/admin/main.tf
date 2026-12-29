locals {
  admin_vm_tool_versions = {
    ansible_core_version = "2.17.8"
    tofu_version         = "1.6.2"
    oras_version         = "1.2.0"
    kubectl_minor        = "" # empty = current stable, resolved at boot
    clusterctl_version   = "1.9.4"
    kind_version         = "0.26.0"
    yq_version           = "4.44.3"
  }
  admin_vm_bootstrap_template_vars = merge(local.admin_vm_tool_versions, {
    admin_username_base64      = base64encode(var.admin_username)
    dns_toolkit_install_script = local.admin_vm_dns_toolkit_install_script
  })
  admin_vm_dns_toolkit_source_directory = "${path.module}/../../scripts/ccf-dns"
  admin_vm_dns_toolkit_directory        = "/opt/csk-dns-toolkit"
  admin_vm_dns_toolkit_files = sort(tolist(fileset(
    local.admin_vm_dns_toolkit_source_directory,
    "*.sh"
  )))
  admin_vm_dns_toolkit_install_script = var.install_admin_vm_dns_toolkit ? join("\n", concat(
    [
      "log \"=== Install Azure DNS toolkit ===\"",
      "DNS_TOOLKIT_DIR=\"${local.admin_vm_dns_toolkit_directory}\"",
      "install -d -m 0755 \"$DNS_TOOLKIT_DIR\"",
    ],
    [
      for index, relative_path in local.admin_vm_dns_toolkit_files : format(
        "install -d -m 0755 %q\ncat > %q <<'CSK_ADMIN_DNS_FILE_%02d_EOF'\n%s\nCSK_ADMIN_DNS_FILE_%02d_EOF\nchmod %s %q",
        dirname("${local.admin_vm_dns_toolkit_directory}/${relative_path}"),
        "${local.admin_vm_dns_toolkit_directory}/${relative_path}",
        index,
        file("${local.admin_vm_dns_toolkit_source_directory}/${relative_path}"),
        index,
        endswith(relative_path, ".sh") ? "0755" : "0644",
        "${local.admin_vm_dns_toolkit_directory}/${relative_path}",
      )
    ],
    [
      "chown -R \"$ADMIN_USER:$WORKSPACE_GROUP\" \"$DNS_TOOLKIT_DIR\"",
      "log \"Azure DNS toolkit installed at $DNS_TOOLKIT_DIR\"",
    ]
  )) : ""
  admin_vm_dns_toolkit_readiness_command = var.install_admin_vm_dns_toolkit ? "for script in /opt/csk-dns-toolkit/*.sh; do test -x \"$script\"; bash -n \"$script\"; done;" : ""
  admin_vm_bootstrap_script = templatefile(
    "${path.module}/../../files/admin-vm-bootstrap.sh.tftpl",
    local.admin_vm_bootstrap_template_vars
  )
}

resource "azurerm_public_ip" "bastion" {
  count = var.create_azure_bastion ? 1 : 0

  name                = "${var.prefix}-bastion-pip"
  location            = var.location
  resource_group_name = var.resource_group_name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_bastion_host" "this" {
  count = var.create_azure_bastion ? 1 : 0

  name                = "${var.prefix}-bastion"
  location            = var.location
  resource_group_name = var.resource_group_name
  sku                 = "Basic"
  tags                = var.tags

  ip_configuration {
    name                 = "configuration"
    subnet_id            = var.bastion_subnet_id
    public_ip_address_id = azurerm_public_ip.bastion[0].id
  }
}

resource "azurerm_public_ip" "admin" {
  count = var.create_admin_vm && var.create_admin_public_ip ? 1 : 0

  name                = "${var.prefix}-admin-pip"
  location            = var.location
  resource_group_name = var.resource_group_name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = var.tags
}

resource "azurerm_network_interface" "admin" {
  count = var.create_admin_vm ? 1 : 0

  name                = "${var.prefix}-admin-nic"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = var.admin_vm_subnet_id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = var.create_admin_public_ip ? azurerm_public_ip.admin[0].id : null
  }

  lifecycle {
    precondition {
      condition     = var.admin_vm_subnet_id != ""
      error_message = "admin_vm_subnet_key must identify a configured private or public subnet."
    }
  }
}

resource "azurerm_linux_virtual_machine" "admin" {
  count = var.create_admin_vm ? 1 : 0

  name                            = "${var.prefix}-admin-vm"
  location                        = var.location
  resource_group_name             = var.resource_group_name
  size                            = var.admin_vm_size
  admin_username                  = var.admin_username
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.admin[0].id]
  tags                            = var.tags

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.admin_ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Premium_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  identity {
    type = "SystemAssigned"
  }

  custom_data = var.bootstrap_admin_vm ? base64encode(local.admin_vm_bootstrap_script) : null

  lifecycle {
    precondition {
      condition     = !var.bootstrap_admin_vm || length(base64encode(local.admin_vm_bootstrap_script)) <= 65536
      error_message = "The base64-encoded admin VM bootstrap exceeds Azure's 64 KiB custom data limit."
    }
  }
}

resource "azurerm_virtual_machine_extension" "admin_bootstrap_readiness" {
  count = var.create_admin_vm && var.bootstrap_admin_vm ? 1 : 0

  name                       = "${var.prefix}-admin-bootstrap-readiness"
  virtual_machine_id         = azurerm_linux_virtual_machine.admin[0].id
  publisher                  = "Microsoft.Azure.Extensions"
  type                       = "CustomScript"
  type_handler_version       = "2.1"
  auto_upgrade_minor_version = true

  settings = jsonencode({
    commandToExecute = "bash -c 'set -euo pipefail; status_rc=0; cloud_init_status=$(cloud-init status --wait 2>&1) || status_rc=$?; printf \"%s\\n\" \"$cloud_init_status\"; if [ \"$status_rc\" -ne 0 ] && ! printf \"%s\\n\" \"$cloud_init_status\" | grep -q \"^status: done$\"; then tail -n 100 /var/log/csk-admin-vm-bootstrap.log; exit \"$status_rc\"; fi; test -f /var/lib/csk-admin-bootstrap/complete || { tail -n 100 /var/log/csk-admin-vm-bootstrap.log; exit 1; }; az version >/dev/null; aws --version >/dev/null; docker --version >/dev/null; podman --version >/dev/null; /opt/csk-venv/bin/ansible --version >/dev/null; tofu version >/dev/null; oras version >/dev/null; flux --version >/dev/null; kubectl version --client >/dev/null; helm version --short >/dev/null; yq --version >/dev/null; clusterctl version >/dev/null; kind version >/dev/null; k9s version >/dev/null; caddy version >/dev/null; systemctl is-active --quiet caddy; ${local.admin_vm_dns_toolkit_readiness_command}'"
  })
}
