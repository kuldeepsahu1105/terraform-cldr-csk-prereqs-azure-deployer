output "client_id" {
  value = var.create_identity ? azuread_application.this[0].client_id : null
}

output "service_principal_object_id" {
  value = var.create_identity ? azuread_service_principal.this[0].object_id : null
}

output "client_secret" {
  value     = var.create_identity && var.create_client_secret ? azuread_application_password.this[0].value : null
  sensitive = true
}

output "client_secret_expiry" {
  value = var.create_identity && var.create_client_secret ? azuread_application_password.this[0].end_date : null
}

output "resource_names" {
  value = {
    application_display_name = local.display_name
    secret_display_name      = local.client_secret_display_name
  }
}

output "graph_propagation_delay" {
  value = var.create_identity ? time_sleep.application_graph_propagation[0].create_duration : null
}

output "owner_object_ids" {
  value = var.create_identity ? sort(tolist(var.owner_object_ids)) : []
}
