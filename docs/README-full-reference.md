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
  Identity --> Entra["Default Entra app + SP\nand client secret"]
  Identity --> RBAC["Default Owner RBAC\nsubscription scope"]
  Root --> Artifacts["Non-secret prerequisites JSON\ncost assumptions\n0600 credential bundle"]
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
| Workload identity | Create | Creates an Entra app/service principal and client secret; product-guide baseline assigns Owner at subscription scope |
| Local Azure credential bundle | Write | Writes the generated workload secret to a mode-0600 gitignored file; set all three credential switches false to opt out |
| Hosted CCF interface | Off | Validation/manual handoff only; no unverified HTTP request |

## Naming and tags

`prefix` is validated once and drives every module-created default name. Explicit overrides are preserved for resource group, VNet, subnet `name`, storage account/container/share, Entra application display name, and generated secret display name.

| Resource | Prefix-derived default |
|---|---|
| Resource group | `<prefix>-csk-prereqs-rg` |
| VNet | `<prefix>-csk-vnet` |
| Private/public subnet | `<prefix>-<subnet-map-key>-snet` |
| Private/public NSG | `<prefix>-csk-private-nsg`, `<prefix>-csk-public-nsg` |
| NAT Gateway/public IP | `<prefix>-csk-nat`, `<prefix>-csk-nat-pip` |
| Azure Bastion/public IP | `<prefix>-bastion`, `<prefix>-bastion-pip` |
| Admin VM/NIC/public IP | `<prefix>-admin-vm`, `<prefix>-admin-nic`, `<prefix>-admin-pip` |
| Storage account | normalized `<prefix><8-char-subscription-hash>`, truncated to 24 characters |
| Blob container/file share | `<prefix>-ccf-artifacts`, `<prefix>-ccf-data` |
| Private DNS VNet link | `<prefix>-<8-char-zone-hash>-link` |
| Entra app/password display | `<prefix>-csk-workload`, `<prefix>-terraform-managed` |
| Artifacts | `<prefix>-csk-prereqs.json`, `<prefix>-cost-assumptions.txt`, `<prefix>-azure-credentials.json` |

DNS zone and delegation names remain explicit because they represent externally governed namespaces. Existing resource IDs retain their existing names. Common tags include `Prefix=<prefix>` and `Deployment=<prefix>-csk-prereqs` in addition to owner, environment, workload, and Terraform management tags.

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

There are two distinct identity concerns:

1. **Terraform deployment identity**: by default the active `az login` user; for automation it can be an existing service principal selected with `azure_authentication_mode = "service_principal"`.
2. **Downstream workload service principal**: created by default with a password for later CCF/AWC handoff.

In default `azure_cli` mode:

```bash
az login
az account set --subscription "<subscription-id-or-name>"
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
```

AzureRM v4 requires an explicit target subscription, while tenant and authentication are discovered from the CLI session. Azure CLI maintains and refreshes its token cache, so there is no supported need to `eval` access-token environment variables as with `aws configure export-credentials`. Avoid exporting the raw result of `az account get-access-token`.

Terraform input precedence is separate from provider environment variables. A legacy `terraform.tfvars` containing `azure_subscription_id = "00000000-..."` is not replaced by `ARM_SUBSCRIPTION_ID`. Remove all placeholder ID lines from loaded tfvars files in CLI mode. The module rejects all-zero UUID inputs and derives effective subscription/tenant metadata from the authenticated `azurerm_client_config`, preventing stale placeholders from reaching role scopes, names, or artifacts.

For unattended automation:

```bash
export ARM_SUBSCRIPTION_ID="..."
export ARM_TENANT_ID="..."
export ARM_CLIENT_ID="..."
read -rsp "Azure deployment client secret: " ARM_CLIENT_SECRET
echo
export ARM_CLIENT_SECRET
terraform plan -var='azure_authentication_mode=service_principal'
```

Provider arguments are nullable so standard `ARM_*` environment variables remain usable. Keep non-secret settings in the selected tfvars file, but export `ARM_CLIENT_SECRET` separately in the Terraform process environment. In CI, source it from the platform secret store; never commit it or pass it with `-var`. Prefer workload federation/OIDC on CI platforms when available.

Hosted CCF robot credentials are separate Terraform inputs and are required only when that interface is enabled:

```bash
read -rsp "CCF robot access key: " TF_VAR_ccf_robot_access_key
echo
export TF_VAR_ccf_robot_access_key
read -rsp "CCF robot secret key: " TF_VAR_ccf_robot_secret_key
echo
export TF_VAR_ccf_robot_secret_key
```

The downstream workload client secret is generated by Terraform and requires no environment input.

The product-guide baseline may specify subscription-level Owner for the deployment identity. That grants Azure resource management and access delegation, but it does not grant Microsoft Graph/Entra directory permission. Because the default creates an application, service principal, and password, the signed-in user or automation identity also needs an approved directory role or admin-consented Microsoft Graph application permission sufficient for those operations. Prefer the narrowest approved directory permission and resource-group Azure scope.

The generated workload identity defaults to `workload_identity_role_names = ["Owner"]`. An empty `workload_identity_scope` resolves to `/subscriptions/<azure_subscription_id>`, matching the broad product-guide baseline. Owner can manage every resource and delegate access across the subscription; it is not a least-privilege recommendation. Replace the role set and scope with product-verified controls wherever possible. Common narrower resource roles may include Network Contributor, Storage Account Contributor, or DNS Zone Contributor, subject to the actual CCF contract. Set `workload_identity_role_names = []` to create the identity/secret without any Azure RBAC assignment.

`data.azuread_client_config.current.object_id` is always included in `azuread_application.this.owners`. Explicit ownership is necessary for reliable application management and deletion with `Application.ReadWrite.OwnedBy`; creation by a principal is not treated as a durable implicit ownership contract. `workload_identity_additional_owner_object_ids` supports team or break-glass owner object IDs, merged as a set so the authenticated deployer owner cannot be removed or duplicated. Entra application ownership is distinct from the workload service principal's Azure RBAC role assignments.

The generated secret is held in Terraform state and, by default, the local bundle. Use an encrypted remote backend with tightly restricted access and rotate it.

### Microsoft Graph application-to-service-principal convergence

The module creates one explicitly owned `azuread_application`, waits `workload_identity_graph_propagation_delay` (default `30s`), and then creates `azuread_service_principal` from the same application client ID. The delay mitigates an upstream intermittent Graph 403 in which a newly created local application is briefly reported as not local, notably under `Application.ReadWrite.OwnedBy` and WIF. Explicit ownership addresses durable manage/delete authorization, while the delay addresses eventual convergence; neither should be mistaken for a general retry mechanism.

Before treating the failure as cross-tenant, verify the Graph access token `tid` and application `appOwnerOrganizationId` both match the intended tenant. The module does not configure `servicePrincipalLockConfiguration`; its mere mention in Graph responses is not evidence that a lock caused the failure. For the exact intermittent 403, retry the unchanged apply after the delay so Terraform reuses the application already in state. Do not broaden permissions or create a new application per attempt.

Upstream evidence: [microsoftgraph/msgraph-bicep-types#324](https://github.com/microsoftgraph/msgraph-bicep-types/issues/324) and [Azure/azure-powershell#29530](https://github.com/Azure/azure-powershell/issues/29530).

## Local credential handoff

`write_local_azure_credentials` defaults to true for downstream systems that cannot yet consume federated identity or a secret manager. Its dependency validation requires the other two default-on switches:

```hcl
create_workload_identity        = true
create_workload_identity_secret = true
write_local_azure_credentials   = true
```

Terraform writes `<artifact_directory>/<prefix>-azure-credentials.json` using `local_sensitive_file` and mode `0600`. Its cross-cloud schema is aligned with the equivalent GCP handoff:

```json
{
  "schema_version": 1,
  "cloud": "azure",
  "provider": "azurerm",
  "tenant_id": "...",
  "subscription_id": "...",
  "identity": {
    "client_id": "...",
    "object_id": "...",
    "client_secret": "...",
    "client_secret_expires_at": "..."
  },
  "role_assignments": [
    { "name": "Owner", "scope": "/subscriptions/..." }
  ],
  "hosted_ccf": {
    "base_url": "...",
    "domain": "...",
    "cloud_credential_name": "...",
    "registration_mode": "manual",
    "registration_path": ""
  }
}
```

Robot credentials, Terraform deployment credentials, storage keys, and tokens are never included. Hosted CCF metadata is included only to identify the later manual/verified registration target.

This is plaintext secret material. Sensitive Terraform flags redact routine output but do not encrypt local files, plans, or state. Run Terraform from an encrypted and access-controlled host, use an approved encrypted transfer, and remove the file immediately after import. Secure overwrite is not dependable on SSD, snapshotting, and copy-on-write storage; full-disk encryption, snapshot retention controls, short credential lifetime, and prompt Entra credential revocation/rotation provide the meaningful controls. Destroying the Terraform resource removes the managed local path but cannot remove copies.

To rotate, replace the `azuread_application_password` resource in a controlled apply, transfer the updated bundle, confirm the consumer, and revoke the previous credential. Prefer workload identity federation/OIDC when supported.

To opt out completely:

```hcl
create_workload_identity        = false
create_workload_identity_secret = false
write_local_azure_credentials   = false
```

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
- The default Azure credential bundle contains a generated secret, is mode `0600`, is gitignored, and still requires secure transfer and deletion.
- Run `scripts/check-repository.sh` before commits.

## Cross-cloud output equivalence

Azure-native resource names differ from GCP, but the root surfaces the same semantic categories: VNet/network and subnet IDs, NSG/firewall controls, NAT status, storage endpoints/resources, DNS IDs/name servers, workload client/object IDs and role scopes, admin VM/Bastion access, prerequisites JSON path, cost report path, sensitive credential bundle path and non-sensitive status, and hosted CCF status. The credential bundle uses `cloud`, `provider`, platform account/tenant identifiers, identity IDs, assigned roles/scopes, secret plus expiry, and hosted registration metadata so downstream orchestration can consume either cloud at the same semantic level.

## CI and documentation

The GitHub Actions workflow authenticates to no Azure subscription; it initializes providers with `-backend=false`, validates syntax/provider schemas, and uses mocked providers to test secretless Azure CLI inputs, service-principal selection, default Owner/subscription scope, explicit empty roles, a narrower Contributor/resource-group override, and complete credential opt-out without creating credentials or writing a real bundle. Real plans belong in an environment-specific pipeline using OIDC or secret-manager-backed service-principal credentials.

`terraform-docs` markers are intentionally omitted from this prose reference. Run `terraform-docs .` for generated input/output tables or enable the configured pre-commit hook when a generated reference section is added.
