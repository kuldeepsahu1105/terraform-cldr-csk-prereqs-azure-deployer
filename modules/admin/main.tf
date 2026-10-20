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
}
