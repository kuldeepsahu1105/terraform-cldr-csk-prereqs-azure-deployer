provider "azurerm" {
  subscription_id = var.azure_authentication_mode == "service_principal" ? var.azure_subscription_id : null
  tenant_id       = var.azure_authentication_mode == "service_principal" ? var.azure_tenant_id : null
  client_id       = var.azure_authentication_mode == "service_principal" ? var.azure_client_id : null
  client_secret   = var.azure_authentication_mode == "service_principal" ? var.azure_client_secret : null
  use_cli         = var.azure_authentication_mode == "azure_cli"

  features {}
}

provider "azuread" {
  tenant_id     = var.azure_authentication_mode == "service_principal" ? var.azure_tenant_id : null
  client_id     = var.azure_authentication_mode == "service_principal" ? var.azure_client_id : null
  client_secret = var.azure_authentication_mode == "service_principal" ? var.azure_client_secret : null
  use_cli       = var.azure_authentication_mode == "azure_cli"
}

data "azurerm_client_config" "current" {}

data "azuread_client_config" "current" {}
