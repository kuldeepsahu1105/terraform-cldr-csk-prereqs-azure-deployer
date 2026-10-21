# Azure CSK, CCF, and AWC prerequisites

Production-oriented Terraform for the Microsoft Azure infrastructure needed before deploying Cloudera CSK, self-managed CCF, and AWC. It is the Azure peer to the AWS prerequisites deployer, using Azure-native networking, identity, DNS, storage, and administration resources.

The default deployment creates a private resource group/VNet with two private subnets and an NSG, plus a downstream Entra workload application/service principal, client secret, subscription-scoped `Owner` assignment, and local mode-`0600` credential bundle. NAT Gateway, public subnets, Azure Bastion, an admin VM, storage, DNS, and hosted CCF registration remain opt-in.

## Quick start

Prerequisites:

- Terraform `>= 1.9`
- Azure CLI with an authenticated account (`az login`)
- An active Azure subscription
- The signed-in user must have sufficient Azure RBAC and Microsoft Graph/Entra permission to create the default resources, application, service principal, password, and role assignment

Default interactive authentication requires no deployment app ID or secret:

```bash
az login
az account set --subscription "<subscription-id-or-name>"

# AzureRM v4 requires an explicit target subscription. This is the closest
# Azure equivalent to exporting credentials from an AWS CLI profile; the
# actual access token stays in the Azure CLI cache and is refreshed by az.
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"

cp terraform.tfvars.sample terraform.tfvars.dev
# Set prefix and feature flags. No app/client credential is required.

terraform init
terraform workspace new dev
terraform plan -var-file=terraform.tfvars.dev
terraform apply -var-file=terraform.tfvars.dev
```

`azure_authentication_mode = "azure_cli"` is the default. The providers discover the tenant and current identity from `az login`; Terraform exports the effective subscription and tenant IDs to non-secret metadata. There is no need to copy the temporary token returned by `az account get-access-token`.

If output still shows `00000000-...`, remove legacy `azure_subscription_id`, `azure_tenant_id`, and `azure_client_id` placeholder lines from every loaded `terraform.tfvars`, `*.auto.tfvars`, or explicit `-var-file`. `ARM_*` variables configure the providers; they do not override `TF_VAR_*`/tfvars values. Current validation rejects all-zero UUID placeholders, and `azure_cli` mode always derives effective IDs from `azurerm_client_config`.

For unattended automation, set `azure_authentication_mode = "service_principal"` and use `ARM_SUBSCRIPTION_ID`, `ARM_TENANT_ID`, `ARM_CLIENT_ID`, and `ARM_CLIENT_SECRET`. Do not put the secret in tfvars. Prefer OIDC/workload federation over a long-lived deployment secret when the execution platform supports it.

## Deployment models

| Model | Important settings |
|---|---|
| Private, routed by enterprise network | Defaults; add corporate routes outside this module as required |
| Private with Azure-managed egress | `enable_nat_gateway = true` |
| Public admin VM | Add a public subnet, set `create_admin_vm = true`, `admin_vm_public_ip = true`, and explicit `admin_source_cidrs` |
| Azure Bastion administration | `create_azure_bastion = true`, `create_admin_vm = true`; VM may stay private |
| Existing resource group/VNet/subnets | Disable create flags and supply names/`existing_id` values |

Example existing-resource entry:

```hcl
create_resource_group = false
resource_group_name   = "shared-platform-rg"
create_vnet           = false
existing_vnet_name    = "shared-hub-vnet"
existing_vnet_resource_group_name = "shared-network-rg"

private_subnets = {
  workers = {
    existing_id = "/subscriptions/.../resourceGroups/.../providers/Microsoft.Network/virtualNetworks/shared-hub-vnet/subnets/workers"
  }
}
```

Set `manage_subnet_nsg_associations = false` when reused subnets already have centrally managed NSGs. Terraform cannot attach two NSGs to one subnet.

## Prefix-driven naming

One validated lowercase `prefix` drives all default names and the `Prefix`/`Deployment` tags. Explicit name variables and subnet `name` fields remain authoritative.

| Surface | Default pattern |
|---|---|
| Resource group / VNet | `<prefix>-csk-prereqs-rg` / `<prefix>-csk-vnet` |
| Subnets / NSGs | `<prefix>-<map-key>-snet`, `<prefix>-csk-{private,public}-nsg` |
| NAT / public IP | `<prefix>-csk-nat`, `<prefix>-csk-nat-pip` |
| Bastion / admin VM | `<prefix>-bastion`, `<prefix>-admin-vm` and matching prefixed NIC/public IP |
| Storage account | normalized `<prefix><subscription-hash>` (3-24 lowercase alphanumeric) |
| Container / file share | `<prefix>-ccf-artifacts`, `<prefix>-ccf-data` |
| Entra application / secret label | `<prefix>-csk-workload`, `<prefix>-terraform-managed` |
| Local artifacts | `<prefix>-csk-prereqs.json`, `<prefix>-cost-assumptions.txt`, `<prefix>-azure-credentials.json` |

Private DNS link names use `<prefix>-<zone-hash>-link`; public/private DNS zone names are explicit because they are externally delegated names. The `resource_names` output reports the effective names for created resources and artifacts.

## Azure credentials and RBAC

### Azure CLI workflow (default)

```bash
az login
az account set --subscription "<subscription-id>"
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
terraform plan -var-file=terraform.tfvars.dev
```

Azure has no direct `eval "$(aws configure export-credentials --format env)"` equivalent for this use case. `az login` stores refreshable tokens in the CLI cache, and both Terraform providers use that session directly. Export only the target subscription ID; do not evaluate or export the raw access-token JSON.

### Service-principal workflow (automation)

```bash
export ARM_SUBSCRIPTION_ID="<subscription-id>"
export ARM_TENANT_ID="<tenant-id>"
export ARM_CLIENT_ID="<client-id>"
export ARM_CLIENT_SECRET="<client-secret>"

az ad app create --display-name "<prefix>-terraform"
az ad sp create --id "<application-client-id>"
az ad app credential reset --id "<application-client-id>"

# Product guides commonly use Owner at subscription scope:
az role assignment create \
  --assignee "<application-client-id>" \
  --role Owner \
  --scope "/subscriptions/<subscription-id>"

terraform plan \
  -var='azure_authentication_mode=service_principal' \
  -var-file=terraform.tfvars.dev
```

Create the deployment service principal before exporting its values. `Owner` at subscription scope is the broad product-guide baseline, not a least-privilege recommendation. Production teams should derive and approve narrower custom/built-in roles from the enabled features and restrict the assignment to a resource group where possible. Identity creation and role assignment additionally require appropriate Microsoft Graph and Azure RBAC permissions.

### Portal workflow

1. Confirm the target subscription is active in **Subscriptions**. For local use, sign in with `az login`; an app registration is not required for provider authentication.
2. In **Microsoft Entra ID > App registrations**, create an application and record its application/client and directory/tenant IDs.
3. Create a client secret under **Certificates & secrets** and store the value immediately in a secret manager.
4. In the subscription or target resource group, open **Access control (IAM)** and assign the service principal. Use Owner only when required by the approved Cloudera workflow; prefer a reviewed least-privilege role.
5. Supply the subscription ID, tenant ID, client ID, and secret through environment variables.

Terraform outputs expose non-secret client/object IDs. By default, Terraform creates a separate downstream workload identity and writes its generated password to the sensitive local credential bundle. The password is also retained in Terraform state.

## Default local credential bundle

These three switches default to `true`:

```hcl
create_workload_identity        = true
create_workload_identity_secret = true
write_local_azure_credentials   = true
```

This writes `<prefix>-azure-credentials.json` with `0600` permissions in `artifact_directory`. The deterministic filename is gitignored and CI fails if a matching file is tracked. The provider-neutral schema contains Azure cloud/provider identifiers, tenant and subscription IDs, workload client and object IDs, assigned role names/scopes, generated client secret and expiry, and non-secret hosted CCF registration metadata. It never contains deployment credentials, robot access/secret keys, storage keys, or tokens.

> **Danger:** this file is plaintext secret material. `local_sensitive_file` suppresses normal CLI display but does not encrypt the file or Terraform state. Generate it only on an encrypted, access-controlled execution host; transfer it through an approved secret channel; then delete it. On SSDs and copy-on-write filesystems, overwrite tools such as `shred` are not reliable—remove the file, expire/revoke the Entra credential after handoff, and rely on full-disk encryption and retention controls. Prefer federated identity when the downstream product supports it.

When the bundle is enabled, `workload_identity_client_secret` returns null so the secret is not also exported as a root output. `azure_credentials_file` and its provider-neutral alias `credential_bundle_file` are sensitive path outputs; `credential_bundle_status` is safe to display.

The workload identity defaults to the product-guide baseline `Owner` role at `/subscriptions/<azure_subscription_id>`. This is highly privileged: it can manage all subscription resources and delegate access. For production least privilege, replace `workload_identity_role_names` with approved narrower roles and set `workload_identity_scope` to a resource group/resource ID. Set the role list to `[]` to create credentials without an assignment. To disable identity and local secret generation entirely, set all three credential switches above to `false`.

## Hosted/managed CCF registration

`enable_hosted_ccf_registration` defaults to `false`, so the normal **CSK -> self-managed CCF -> AWC** path is independent.

No authoritative public hosted CCF endpoint, robot authentication scheme, or Azure credential payload contract is currently available. This repository therefore makes **no guessed API call**. Enabling the interface validates all required inputs and returns a non-secret manual handoff:

- CCF base URL
- domain/organization
- robot access key and robot secret key
- cloud credential name
- Azure client ID, client secret, tenant ID, and subscription ID

Robot and Azure secrets are sensitive and are never returned by root outputs or written to artifacts. `contract` mode reserves explicit path/method/header/payload inputs for a future verified transport implementation but still performs no network call. Obtain the exact contract from authenticated Cloudera partner/product documentation before implementing transport.

## Outputs and artifacts

After apply:

```bash
terraform output
terraform output -raw csk_prereqs_json_file
terraform output -raw cost_report_file
```

Generated files:

- `<prefix>-csk-prereqs.json`: non-secret downstream input bundle
- `<prefix>-cost-assumptions.txt`: enabled cost drivers and assumptions, not a price quote
- `<prefix>-azure-credentials.json`: default sensitive credential handoff, mode `0600`; disable all three workload credential switches to opt out

See [the full reference](docs/README-full-reference.md) for feature dependencies, module layout, security decisions, and operating guidance.

## Development

```bash
make fmt
make init
make validate
make check
```

CI runs `terraform fmt -check`, `terraform init -backend=false`, `terraform validate`, mocked Azure CLI/service-principal authentication plus default Owner/subscription-scope and override tests, and repository secret/artifact checks. Pre-commit runs Terraform formatting, validation, and terraform-docs generation.

<!-- BEGIN_TF_DOCS -->
<!-- END_TF_DOCS -->
