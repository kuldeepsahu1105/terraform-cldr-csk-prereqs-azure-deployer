locals {
  dns_public_zone_scopes = merge(
    var.create_public_dns_zone ? { "managed:${local.public_dns_zone_name}" = module.dns.public_zone_id } : {},
    { for id in var.dns_public_zone_resource_ids : "existing:${id}" => id },
  )

  dns_private_zone_scopes = merge(
    var.create_private_dns_zones ? {
      for name in local.private_dns_zone_names : "managed:${name}" => module.dns.private_zone_ids[name]
    } : {},
    { for id in var.dns_private_zone_resource_ids : "existing:${id}" => id },
  )

  dns_assignment_principals = {
    admin_vm     = module.admin.vm_identity_principal_id
    workload_app = module.identity.service_principal_object_id
  }

  dns_assignment_subjects = concat(
    var.create_admin_vm ? ["admin_vm"] : [],
    var.create_workload_identity ? ["workload_app"] : [],
  )

  dns_public_assignment_pairs = {
    for pair in setproduct(local.dns_assignment_subjects, keys(local.dns_public_zone_scopes)) :
    "${pair[0]}|${pair[1]}" => {
      principal_id = local.dns_assignment_principals[pair[0]]
      scope        = local.dns_public_zone_scopes[pair[1]]
    }
  }

  dns_private_assignment_pairs = {
    for pair in setproduct(local.dns_assignment_subjects, keys(local.dns_private_zone_scopes)) :
    "${pair[0]}|${pair[1]}" => {
      principal_id = local.dns_assignment_principals[pair[0]]
      scope        = local.dns_private_zone_scopes[pair[1]]
    }
  }

  dns_public_a_record_actions = [
    "Microsoft.Network/dnsZones/read",
    "Microsoft.Network/dnsZones/A/read",
    "Microsoft.Network/dnsZones/A/write",
  ]

  dns_private_a_record_actions = [
    "Microsoft.Network/privateDnsZones/read",
    "Microsoft.Network/privateDnsZones/A/read",
    "Microsoft.Network/privateDnsZones/A/write",
  ]

  subscription_scope = "/subscriptions/${local.effective_subscription_id}"
}

resource "azurerm_role_definition" "dns_public_a_record_operator" {
  for_each = length(local.dns_public_zone_scopes) > 0 ? { public = true } : {}

  name        = "${var.prefix}-public-dns-a-record-operator"
  scope       = local.subscription_scope
  description = "Read and create or update A records in explicitly assigned public DNS zones."

  lifecycle {
    precondition {
      condition = alltrue([
        for id in var.dns_public_zone_resource_ids :
        lower(split("/", id)[2]) == lower(local.effective_subscription_id)
      ])
      error_message = "Public DNS zone resource IDs must belong to the active Azure subscription."
    }
  }

  permissions {
    actions = local.dns_public_a_record_actions
  }

  assignable_scopes = [local.subscription_scope]
}

resource "azurerm_role_definition" "dns_private_a_record_operator" {
  for_each = length(local.dns_private_zone_scopes) > 0 ? { private = true } : {}

  name        = "${var.prefix}-private-dns-a-record-operator"
  scope       = local.subscription_scope
  description = "Read and create or update A records in explicitly assigned private DNS zones."

  lifecycle {
    precondition {
      condition = alltrue([
        for id in var.dns_private_zone_resource_ids :
        lower(split("/", id)[2]) == lower(local.effective_subscription_id)
      ])
      error_message = "Private DNS zone resource IDs must belong to the active Azure subscription."
    }
  }

  permissions {
    actions = local.dns_private_a_record_actions
  }

  assignable_scopes = [local.subscription_scope]
}

resource "azurerm_role_assignment" "dns_public_a_record_operator" {
  for_each = local.dns_public_assignment_pairs

  scope              = each.value.scope
  role_definition_id = azurerm_role_definition.dns_public_a_record_operator["public"].role_definition_resource_id
  principal_id       = each.value.principal_id
  principal_type     = "ServicePrincipal"
}

resource "azurerm_role_assignment" "dns_private_a_record_operator" {
  for_each = local.dns_private_assignment_pairs

  scope              = each.value.scope
  role_definition_id = azurerm_role_definition.dns_private_a_record_operator["private"].role_definition_resource_id
  principal_id       = each.value.principal_id
  principal_type     = "ServicePrincipal"
}
