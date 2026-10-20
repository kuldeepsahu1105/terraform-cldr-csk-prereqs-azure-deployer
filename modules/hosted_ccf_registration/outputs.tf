output "status" {
  value = !var.enabled ? "disabled" : terraform_data.validation[0].output.status
}

output "manual_handoff" {
  description = "Non-secret instructions for the manual registration handoff."
  value = !var.enabled ? null : {
    ccf_base_url          = var.ccf_base_url
    domain                = var.ccf_domain
    cloud_credential_name = var.cloud_credential_name
    provider              = "azure"
    instruction           = "Register the supplied Azure service principal through the authenticated hosted CCF workflow. Obtain endpoint/auth/payload details from Cloudera before automating."
  }
}
