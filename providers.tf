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

provider "aws" {
  region     = var.route53_region
  access_key = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? var.route53_access_key_id : null
  secret_key = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? var.route53_secret_access_key : null
  token      = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" && var.route53_session_token != "" ? var.route53_session_token : null
}

data "azurerm_client_config" "current" {}

data "azuread_client_config" "current" {}
