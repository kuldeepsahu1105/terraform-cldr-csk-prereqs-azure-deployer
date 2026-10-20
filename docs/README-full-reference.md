# Full reference

## Architecture

```mermaid
flowchart TB
  Operator["Operator / CI"] --> Root["Terraform root module"]
  Root --> RG["Resource group\ncreate or reuse"]
  Root --> Network["Network module"]
  Root --> Admin["Admin module"]
  Root --> Storage["Storage module"]
  Root --> DNS["DNS module"]
  Root --> Identity["Identity module"]
  Root --> Hosted["Hosted CCF interface\ndefault off / manual"]
  Network --> VNet["VNet\ncreate or reuse"]
  Network --> Private["Private subnets + NSG"]
  Network --> Public["Optional public subnets + NSG"]
  Network --> NAT["Optional NAT Gateway"]
  Admin --> Bastion["Optional Azure Bastion"]
  Admin --> VM["Optional Ubuntu admin VM"]
  Storage --> SA["Optional StorageV2\nblob / Azure Files"]
  DNS --> Zones["Optional public/private zones\nand parent delegation"]
  Identity --> Entra["Optional Entra app + SP"]
  Identity --> RBAC["Optional scoped RBAC"]
  Root --> Artifacts["Non-secret prerequisites JSON\ncost assumptions"]
```

The root module coordinates dependencies and tagging. Feature implementations live in focused child modules under `modules/`; downstream tools consume root outputs and the generated JSON rather than child-module internals.

## Resource behavior and dependencies

| Feature | Default | Dependencies and behavior |
|---|---:|---|
| Resource group | Create | Set `create_resource_group = false` and provide its name to reuse |
| VNet | Create | Set `create_vnet = false` and provide `existing_vnet_name` in the selected resource group |
| Private subnets | Two | Every entry sets exactly one of `address_prefixes` or `existing_id` |
| Public subnets | None | Needed only for a directly public admin path; Azure NAT does not require one |
| NSGs | Create/associate | Set `manage_subnet_nsg_associations = false` for centrally managed existing subnets |
| NAT Gateway | Off | Attaches to every configured private subnet |
| Azure Bastion | Off | Creates `AzureBastionSubnet` from `azure_bastion_subnet_cidr` and a Standard public IP |
| Admin VM | Off | Requires an OpenSSH public key and a valid configured subnet key |
| Admin public IP | Off | Requires non-empty `admin_source_cidrs`; private/Bastion access is preferred |
| Storage | Off | StorageV2, ZRS, TLS 1.2, no anonymous nested-item access |
| Storage firewall | Open Azure network by default | Set `storage_allowed_subnet_keys` to switch default action to Deny and allow selected service-endpoint subnets |
| Public DNS | Off | Optional NS delegation into an existing Azure DNS parent zone |
| Private DNS | Off | Creates and links every named private zone to the selected VNet |
| Workload identity | Off | Creates Entra app/service principal; role assignments and secret are separately opt-in |
| Hosted CCF interface | Off | Validation/manual handoff only; no unverified HTTP request |

## Networking

Subnet map keys become subnet names for created subnets and stable output keys for both created and reused subnets. Private entries can include service endpoints and Azure subnet delegations:

```hcl
private_subnets = {
  workers = {
    address_prefixes  = ["10.42.1.0/24"]
    service_endpoints = ["Microsoft.Storage"]
    delegations = [{
      name    = "example"
      service = "Microsoft.ContainerInstance/containerGroups"
      actions = ["Microsoft.Network/virtualNetworks/subnets/action"]
    }]
  }
}
```

The private NSG has no inbound allow rule by default. Add only the ports and sources required by the approved CSK/CCF architecture. Azure platform default NSG rules still apply. Public SSH is never opened implicitly.

Zone-redundant NAT public IPs may not be supported in every region/offer. If deployment policy requires regional zone selection, adapt `modules/network` to an approved zone set before apply.

## Storage

The optional account is intended for downstream artifacts or shared data, not Terraform state. It uses HTTPS-only traffic, TLS 1.2, ZRS, private blob containers, and disabled anonymous nested-item access. Shared keys remain enabled because downstream CCF/AWC integration requirements vary; disable them only after confirming Entra-only support.

Storage access keys are not outputs. Use a separate, reviewed secret-delivery workflow if a downstream product contract requires them.

## Identity and access

There are two distinct identities:

1. **Terraform deployment service principal**: passed to the `azurerm` and `azuread` providers. It must already exist.
2. **Optional downstream workload service principal**: created only with `create_workload_identity = true`.

The product-guide baseline may specify subscription-level Owner for the deployment principal. That grants both resource management and access delegation. Prefer a resource-group scope and feature-specific roles after testing the exact Cloudera operations. Common needs can include Network Contributor, Storage Account Contributor, DNS Zone Contributor, and User Access Administrator, but this repository intentionally does not guess or auto-assign these.

When `create_workload_identity_secret = true`, the secret is held in Terraform state and a sensitive output. Use an encrypted remote backend with tightly restricted access, transfer the value into a secret manager, and rotate it.

## Existing-resource mode

Resource groups and VNets are looked up by name. Subnets are reused by resource ID because they may be managed by another state or team. This avoids Terraform trying to import or mutate the subnet itself. Associations such as NSGs and NAT Gateway are still managed unless disabled, so coordinate ownership first.

For a fully shared network:

```hcl
create_resource_group            = false
resource_group_name              = "platform-rg"
create_vnet                      = false
existing_vnet_name               = "platform-vnet"
existing_vnet_resource_group_name = "network-rg"
manage_subnet_nsg_associations   = false
enable_nat_gateway               = false

private_subnets = {
  workers-a = { existing_id = "/subscriptions/.../subnets/workers-a" }
  workers-b = { existing_id = "/subscriptions/.../subnets/workers-b" }
}
```

## Hosted CCF boundary

Reachable public documentation does not establish an authoritative hosted CCF cloud-credential creation endpoint, robot-user authentication convention, or provider payload. Hosted CCF is distinct from CDP Public Cloud APIs.

The module at `modules/hosted_ccf_registration` therefore:

- remains disabled by default;
- validates URL, organization/domain, both robot values, credential name, and all four Azure credential values only when enabled;
- never executes `curl`, a local process, or any network transport;
- never returns robot or Azure secret values;
- emits only a non-secret manual handoff status;
- reserves explicit path/method/header/payload fields for a later verified contract.

Do not implement transport until Cloudera supplies authenticated product/partner documentation or a tested contract. When that happens, keep secrets in process environment/stdin rather than command arguments, redact response bodies, fail on non-2xx responses, and add contract tests.

## Cost report

The report lists selected cost drivers rather than embedding prices. Azure retail pricing depends on region, currency, agreement, redundancy, data volume, and time. Evaluate at least NAT Gateway hours/data, Bastion hours/data, VM/managed disk, public IPs, storage capacity/operations/egress, and DNS zones/queries in the Azure Pricing Calculator.

## State and secrets

- Use a remote `azurerm` backend with state locking and restricted access for production.
- Do not commit `terraform.tfvars*`, plans, state, generated artifacts, or CLI authentication files.
- Provider and hosted CCF secrets are sensitive inputs but still may exist in Terraform state when referenced by resources.
- Root-generated JSON and reports contain no secret values.
- Run `scripts/check-repository.sh` before commits.

## CI and documentation

The GitHub Actions workflow authenticates to no Azure subscription; it initializes providers with `-backend=false` and validates syntax/provider schemas. Real plans belong in an environment-specific pipeline using OIDC or secret-manager-backed service-principal credentials.

`terraform-docs` markers are intentionally omitted from this prose reference. Run `terraform-docs .` for generated input/output tables or enable the configured pre-commit hook when a generated reference section is added.
