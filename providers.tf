provider "azurerm" {
  subscription_id = var.azure_subscription_id
  tenant_id       = var.azure_tenant_id
  client_id       = var.azure_authentication_mode == "service_principal" ? var.azure_client_id : null
  client_secret   = var.azure_authentication_mode == "service_principal" ? var.azure_client_secret : null
  use_cli         = var.azure_authentication_mode == "azure_cli"

  features {}
}

provider "azuread" {
  tenant_id     = var.azure_tenant_id
  client_id     = var.azure_authentication_mode == "service_principal" ? var.azure_client_id : null
  client_secret = var.azure_authentication_mode == "service_principal" ? var.azure_client_secret : null
  use_cli       = var.azure_authentication_mode == "azure_cli"
}

data "azurerm_client_config" "current" {}
