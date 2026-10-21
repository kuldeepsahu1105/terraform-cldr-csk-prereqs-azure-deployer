locals {
  display_name               = var.display_name != "" ? var.display_name : "${var.prefix}-csk-workload"
  client_secret_display_name = var.client_secret_display_name != "" ? var.client_secret_display_name : "${var.prefix}-terraform-managed"
}

resource "azuread_application" "this" {
  count = var.create_identity ? 1 : 0

  display_name = local.display_name
  owners       = var.owner_object_ids
}

resource "time_sleep" "application_graph_propagation" {
  count = var.create_identity ? 1 : 0

  create_duration = var.graph_propagation_delay

  depends_on = [azuread_application.this]
}

resource "azuread_service_principal" "this" {
  count = var.create_identity ? 1 : 0

  client_id = azuread_application.this[0].client_id

  depends_on = [time_sleep.application_graph_propagation]
}

resource "time_static" "client_secret_created" {
  count = var.create_identity && var.create_client_secret ? 1 : 0
}

resource "azuread_application_password" "this" {
  count = var.create_identity && var.create_client_secret ? 1 : 0

  application_id = azuread_application.this[0].id
  display_name   = local.client_secret_display_name
  end_date       = timeadd(time_static.client_secret_created[0].rfc3339, var.secret_end_date_relative)
}

resource "azurerm_role_assignment" "this" {
  for_each = var.create_identity ? var.role_names : []

  scope                = var.role_scope
  role_definition_name = each.value
  principal_id         = azuread_service_principal.this[0].object_id
  principal_type       = "ServicePrincipal"
}
