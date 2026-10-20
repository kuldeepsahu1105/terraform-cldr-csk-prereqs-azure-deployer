resource "terraform_data" "validation" {
  count = var.enabled ? 1 : 0

  input = {
    status = var.mode == "manual" ? "manual_handoff_required" : "verified_contract_pending_transport"
  }

  lifecycle {
    precondition {
      condition     = can(regex("^https://", var.ccf_base_url))
      error_message = "ccf_base_url must be a non-empty HTTPS URL when hosted CCF registration is enabled."
    }

    precondition {
      condition = alltrue([
        length(trimspace(var.ccf_domain)) > 0,
        length(nonsensitive(var.robot_access_key)) > 0,
        length(nonsensitive(var.robot_secret_key)) > 0,
        length(trimspace(var.cloud_credential_name)) > 0,
        length(trimspace(var.azure_client_id)) > 0,
        length(nonsensitive(coalesce(var.azure_client_secret, ""))) > 0,
        length(trimspace(var.azure_tenant_id)) > 0,
        length(trimspace(var.azure_subscription_id)) > 0
      ])
      error_message = "Hosted CCF registration requires domain/organization, robot credentials, cloud credential name, and all Azure credential fields."
    }

    precondition {
      condition = var.mode != "contract" || (
        length(trimspace(var.registration_path)) > 0 &&
        length(trimspace(var.registration_method)) > 0 &&
        can(jsondecode(nonsensitive(var.registration_headers_json))) &&
        can(jsondecode(nonsensitive(var.registration_payload_json)))
      )
      error_message = "contract mode requires a verified path, method, headers JSON object, and payload JSON object."
    }
  }
}
