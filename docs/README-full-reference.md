# Full reference

## Configuration and pre-run checklists

Run commands from the repository root. Use the [README quick start](../README.md#quick-start)
for authentication and the [secret export runbook](README-operational-reference.md#secret-export-runbook)
for secret input. The same root module supports new or existing networks, optional
administration/storage/DNS, and the hosted CCF manual interface; there is no
separate deployment script or `.env` template.

### Edit source configuration, not generated files

Create the environment-specific file once; do not copy over an existing configuration:

```bash
cp terraform.tfvars.sample terraform.tfvars.dev
vi terraform.tfvars.dev
```

Press `i` to enter insert mode. Press `Esc`, type `:wq`, and press Enter to save
and quit. To discard unsaved changes, use `Esc`, `:q!`, Enter.

`terraform.tfvars.sample` is the tracked template; edit the local
`terraform.tfvars.dev` copy for a deployment. `variables.tf` defines the actual
input names, types, defaults, and validation; `providers.tf`, `main.tf`, and
`modules/` implement them and are not per-environment configuration files.
`terraform.tfvars.dev` is gitignored. Other custom filenames are not necessarily
ignored: verify with `git check-ignore <filename>` before saving sensitive data.

Never hand-edit generated `terraform.tfstate`/`terraform.tfstate.*`, `.terraform/`,
saved `*.tfplan` plans, `<prefix>-csk-prereqs.json`,
`<prefix>-cost-assumptions.txt`, or `<prefix>-azure-credentials.json`.
Change source inputs and regenerate through a reviewed Terraform run instead.
Do not manually edit `.terraform.lock.hcl` or the README's `BEGIN_TF_DOCS` /
`END_TF_DOCS` section; use Terraform or the existing `make docs` target respectively.
The credential bundle, plans, and state can contain plaintext secrets even when
console output is redacted; never print, paste, or commit them.

### Authentication and input loading

| Workflow | Verify before running |
|---|---|
| Default interactive Azure CLI | `azure_authentication_mode = "azure_cli"` (or omit it); run `az login`, select the intended subscription with `az account set`, then export `ARM_SUBSCRIPTION_ID` from `az account show --query id -o tsv`. No deployment client ID or secret is required. |
| Existing deployment service principal | Set `azure_authentication_mode = "service_principal"` in `terraform.tfvars.dev`; provide `ARM_SUBSCRIPTION_ID`, `ARM_TENANT_ID`, `ARM_CLIENT_ID`, and secret-store-backed `ARM_CLIENT_SECRET` in the Terraform process environment. The principal must already exist and be authorized. |
| Hosted CCF interface only | In addition to Azure authentication, export `TF_VAR_ccf_robot_access_key` and `TF_VAR_ccf_robot_secret_key` securely when `enable_hosted_ccf_registration = true`. These do not authenticate the Azure providers. |

There is no `.env` loader: Terraform does not read `.env` automatically.
Use tfvars for non-secret feature settings and environment variables for Azure
deployment and CCF robot secrets. Route 53 credentials may also be supplied in
protected, untracked tfvars; see the DNS section below.
`TF_VAR_ccf_robot_access_key` supplies the `ccf_robot_access_key` input;
`TF_VAR_ccf_robot_secret_key` supplies `ccf_robot_secret_key`.
`ARM_*` variables configure providers; they are not Terraform input overrides.
Optional `azure_subscription_id`, `azure_tenant_id`, `azure_client_id`, and
`azure_client_secret` inputs are passed to providers only in service-principal
mode; explicit non-null inputs take precedence over provider environment values.
Leave these inputs unset/null when using `ARM_*`; never store `azure_client_secret`
in tfvars or `-var`. In CLI mode remove stale ID placeholders from every loaded file.

Terraform loads `TF_VAR_<input-name>` first, then `terraform.tfvars`,
`terraform.tfvars.json`, and `*.auto.tfvars` / `*.auto.tfvars.json` in lexical order,
then explicit `-var` / `-var-file` options in command-line order (later wins).
`terraform.tfvars.dev` is **not** auto-loaded: pass
`-var-file=terraform.tfvars.dev` on every plan/apply invocation. Workspaces select
state, not a tfvars file or Azure account. A secret left in an auto-loaded file can
override its `TF_VAR_*` environment value; remove it rather than adding another override.

Replace all `<...>`, `...`, sample `awcdev`, example DNS/resource names, CIDRs, and
`ssh-ed25519 AAAA...` values with reviewed deployment values where used.
All-zero Azure UUIDs are rejected. Do not substitute a private SSH key for
`admin_ssh_public_key`. Use the secret runbook's Bash hidden-input prompts or a CI
secret store; do not echo secrets, enable shell tracing, or put them in shell history.
OIDC/federation requires platform/provider-specific setup; selecting
`service_principal` alone does not configure federation.

### Required and default-on settings

- [ ] **Required input:** set `prefix` (4-16 lowercase letters/digits/hyphens,
  starting with a letter and ending with a letter/digit). It is the only root
  variable without a Terraform default. Set `base_dns_domain` to an owned domain
  for default-on application DNS, or explicitly name each enabled zone. Review the Cloudera VPN `admin_source_cidrs`
  defaults. An SSH key is generated unless
  `admin_ssh_public_key` is provided. Review `location`
  (default `eastus`), `owner`, and
  `tags`; a reused resource group's location is used instead of `location`.
- [ ] **Network defaults:** review `create_resource_group`, `resource_group_name`,
  `create_vnet`, `vnet_name`, `vnet_address_space`, and `private_subnets`.
  The sample and variable defaults use `private-1` / `private-2` and
  `public-1`. Keep subnet keys distinct across private/public maps.
  Every subnet needs exactly one of `address_prefixes` or `existing_id`;
  `name` is an optional override. Confirm CIDRs fit the selected VNet without overlap.
- [ ] **Access and egress:** review `manage_subnet_nsg_associations`,
  `private_inbound_rules`, and `enable_nat_gateway`. Empty private rules do not
  remove Azure default NSG rules. NAT provides private subnet internet egress;
  arrange approved enterprise/Cloudera internal routes separately.
- [ ] **Default infrastructure costs and exposure:** a public IP on the jump VM,
  NAT Gateway and its public IP, Premium NFS provisioned capacity, storage, and
  DNS zones are billable. By default, public subnet NSGs allow SSH and HTTPS from
  `admin_source_cidrs`. `public_ingress_cidrs` optionally permits every IP
  protocol and port from its configured IPv4/IPv6 ranges, including SSH and
  HTTPS independently of those admin CIDRs; unrestricted IPv4 and IPv6 `/0`
  networks are rejected. Azure subnets are VNet children; view them in the VNet
  Subnets blade. A public subnet name does not itself assign a public IP.
  Review all changes for existing deployments before applying; old tfvars values
  override the new defaults.
- [ ] **Privileged default identity:** approve or override
  `create_workload_identity`, `create_workload_identity_secret`,
  `write_local_azure_credentials`, `workload_identity_role_names` (default
  `["Contributor", "Storage Blob Data Contributor"]`), and
  `workload_identity_scope` (empty means the authenticated subscription).
  Contributor is the CCF resource-management requirement and cannot assign
  roles; the blob role is separate data-plane access for downstream block
  staging, commit, and listing. Confirm Azure RBAC and separate Entra
  permissions.
  Optional `workload_identity_display_name`,
  `workload_identity_additional_owner_object_ids`,
  `workload_identity_secret_display_name`,
  `workload_identity_secret_end_date_relative` (default `2160h`), and
  `workload_identity_graph_propagation_delay` (default `30s`) control naming,
  ownership, lifetime, and convergence. Additional owners are Entra object IDs,
  not client IDs. Set the role list to `[]` for no assignment; set all three
  identity/secret/bundle switches false to opt out completely.
- [ ] **Artifacts:** review `artifact_directory` (default `.`),
  `write_csk_prereqs_json`, and `write_cost_report` (both default true).
  Restrict access to the execution host and approve secret-bundle handoff,
  retention, and rotation before leaving `write_local_azure_credentials` enabled.

### Conditional feature settings in `terraform.tfvars.dev`

Verify the enabled defaults and disable features not needed. All names below are
root Terraform parameters unless shown as map fields.

| Selected workflow | Required values and optional controls to verify |
|---|---|
| Reuse resource group | `create_resource_group = false` requires `resource_group_name`. Confirm read/access permissions and its region. |
| Reuse VNet/subnets | `create_vnet = false` requires `existing_vnet_name`; set `existing_vnet_resource_group_name` if different from the selected resource group. Supply complete subnet `existing_id` values in `private_subnets` / `public_subnets`, not abbreviated `/subscriptions/...` examples. Verify IDs belong to the intended VNet. Set `manage_subnet_nsg_associations = false` for centrally managed associations and leave `enable_nat_gateway = false` unless taking ownership of NAT associations. Nonempty `public_ingress_cidrs` still manages public associations, and conflicts with existing NSGs fail rather than being replaced. Reuse still creates NSGs; it does not import the existing network. |
| Managed private egress | `enable_nat_gateway = true`; review `nat_gateway_idle_timeout_minutes` (4-120, default 10), regional zone support, and costs. It associates every configured private subnet, including reused IDs, without needing a public subnet. |
| Private/Bastion administration | `create_azure_bastion = true` creates a new `AzureBastionSubnet` even in an existing VNet; verify no conflicting subnet and review `azure_bastion_subnet_cidr` (IPv4 `/26` or larger). Set `admin_vm_public_ip = false` and select a private subnet for the VM. Bastion alone does not create a VM. `bootstrap_admin_vm` enables prerequisite installation and readiness checks by default. |
| Direct public admin VM | Enabled by default. Review `admin_source_cidrs`; the default `public-1` subnet is selected by `admin_vm_subnet_key`. An empty `admin_ssh_public_key` generates a 4096-bit RSA key in `./<prefix>-azure-bastion-ssh-key.pem` with mode `0600`; providing a public key suppresses generation. Both the PEM and Terraform state contain the private key and require protection. SSH and HTTPS admin rules are on the public NSG only; a private subnet selection does not automatically receive them. HTTP/80 is not opened by default. |
| Public application ingress | `public_ingress_cidrs` defaults to `[]`. Set approved IPv4/IPv6 CIDRs only after accepting all IP protocols and ports to all public subnets. Nonempty values make Terraform manage public NSG associations even when `manage_subnet_nsg_associations = false`. Existing conflicting NSGs block the operation; matching existing associations need explicit import. Before emptying the CIDRs with association management disabled, set `retain_public_nsg_associations = true` to retain public associations without managing private ones. `prevent_destroy` blocks detaching or replacing managed public associations, including during normal destruction; it does not protect resources whose configuration has been removed. Switching the association flag from true to false also plans to detach Terraform-owned private associations. Check current associations and coordinate ownership before applying or destroying: external changes between plan and apply or destroy are not protected. |
| Downstream storage | `create_storage_account = true`; optional `storage_account_name` must be globally unique, 3-24 lowercase alphanumeric characters. Review `create_blob_container` (default true), `blob_container_name`, `create_file_share` (default false), `file_share_name`, and `file_share_quota_gb` (1-102400). Azure Files is a child resource of the storage account and therefore uses its resource group; the generated prerequisites JSON and `storage_file_share_resource_group_name` output expose that group when the share is enabled. Set `storage_allowed_subnet_keys` to valid private subnet keys for a deny-by-default firewall and confirm `Microsoft.Storage` service endpoints on those subnets; empty means network access is allowed, not private-only. Private subnet map fields `service_endpoints` and `delegations` configure created subnets only; reused subnets must already meet requirements. This account is not the Terraform backend. |
| CCF shared filesystem | `create_nfs_file_share = true` creates a separate Premium `FileStorage` account (`Premium_LRS`), NFS Azure Files share, private endpoint targeting the `file` subresource, and private DNS integration in the VNet region. Review globally unique `nfs_storage_account_name`, `nfs_file_share_name`, `nfs_file_share_quota_gb` (100-102400), and `nfs_private_endpoint_subnet_key`. The existing SMB share above does not satisfy CCF's NFS requirement. If using `nfs_private_dns_zone_id`, the existing `privatelink.file.core.windows.net` zone must already be linked to the VNet. See the [CCF Azure prerequisites runbook](ccf-azure-prerequisites-runbook.md) for all three provisioning paths and network checks. |
| Private DNS | Default on; empty `private_dns_zone_names` derives `<prefix>.<base_dns_domain>`. Confirm ownership and VNet split-horizon behavior. |
| Public DNS and delegation | Default on; empty `public_dns_zone_name` derives the same name. Default Route 53 delegation requires a unique `parent_dns_zone_name` in the intended AWS account and credentials as `route53_access_key_id` and `route53_secret_access_key` (plus `route53_session_token` for temporary credentials), supplied in protected untracked tfvars or via `TF_VAR_*`. Alternatively set `parent_dns_provider = "azure"` and supply `parent_dns_zone_name`, `parent_dns_resource_group_name`, and a matching relative `delegation_record_name`. Set `create_parent_dns_delegation = false` for manual delegation, when public DNS is disabled, or before using the [isolated Route 53 root](../route53-delegation/README.md). Review ownership before creating or importing an NS record. |
| Hosted CCF manual handoff | `enable_hosted_ccf_registration = true` requires HTTPS `ccf_base_url`, `ccf_domain`, `ccf_cloud_credential_name`, and both robot secrets exported as `TF_VAR_*`. Keep `create_workload_identity` and `create_workload_identity_secret` true: Azure client ID/secret come from that module, not from deployment credentials. `hosted_ccf_mode` defaults to `manual`. `contract` additionally requires verified `ccf_registration_path`, `ccf_registration_method`, and valid `ccf_registration_headers_json` / `ccf_registration_payload_json`; supply sensitive JSON through `TF_VAR_*` or a secret store, not tfvars. Neither mode makes a registration API call; contract transport is not implemented. |

Existing deployments using the previous derived `ccfazure.<prefix>.<base_dns_domain>`
name should explicitly set both zone-name overrides to their existing names to
avoid replacement. See the [DNS migration warning](README-operational-reference.md#prefix-driven-naming)
before changing zone names or delegation.
Using the same prefix and domain across providers collides at the public NS
delegation; use distinct prefixes or coordinate shared DNS ownership.

For a created file share, the `storage_file_share_resource_group_name` output and `storage.file_share_resource_group_name` in the prerequisites JSON identify the storage account's resource group, whether created or reused. They are null when no share is created.
The NFS account, share, private endpoint, and DNS integration have separate
outputs and prerequisites JSON fields. They are null when
`create_nfs_file_share = false`.

**Admin VM:** for a VM on the first sample private subnet, edit the existing file:

```bash
vi terraform.tfvars.dev
```

Set `admin_vm_subnet_key = "private-1"` and `admin_vm_public_ip = false`.
Review `private_inbound_rules` for approved Bastion/private SSH access; the module
does not automatically add private SSH rules.

**Admin VM bootstrap:** `bootstrap_admin_vm` defaults to `true` and requires
`create_admin_vm = true`. When enabled, Ubuntu
cloud-init installs Azure CLI, AWS CLI v2, Docker, Podman and its explicit
`passt` package (`pasta` for rootless networking), `make`, Ansible Core and collections,
OpenTofu, ORAS, Flux, kubectl, Helm, yq, clusterctl, kind, k9s, and Caddy. APT
uses retries and bounded timeouts, disables optional language/AppStream/
command-not-found indexes, and omits package recommendations; it does not
rewrite Azure's Ubuntu mirrors or weaken package-signature checks. The bootstrap
verifies `make --version` and `pasta --version` before continuing, so missing
or failing prerequisites stop cloud-init. Tool versions match the AWS
deployer's pinned baseline where applicable; Azure CLI, Helm, Flux, and k9s use
their upstream package/install channels. The bootstrap does not log in or save
credentials. After granting the VM's system-assigned identity the required
roles, use `az login --identity`.

When Azure DNS zones are created here, the root module defines separate
subscription-assignable public/private A-record roles and assigns them at each
zone scope to the workload service principal and admin VM managed identity.
The roles include zone read and A-record read/write only: they cannot delete
zones, delete record sets, or modify other record types. For reused zones, add
their full resource IDs with `dns_public_zone_resource_ids` and
`dns_private_zone_resource_ids`; these IDs must belong to the active
subscription. The deployer needs permission to create custom role definitions
and role assignments. The workload identity defaults to subscription
`Contributor` for CCF resource management; it cannot assign roles.

The separate `install_admin_vm_dns_toolkit` switch also defaults to `true` and
requires `bootstrap_admin_vm = true`. When enabled, Terraform embeds the
checked-out `scripts/ccf-dns` shell scripts into Azure custom data and installs
them under `/opt/csk-dns-toolkit`; the VM makes no Git clone or unpinned
download for these files. This keeps the base64-encoded bootstrap below Azure's
64 KiB custom-data limit. The toolkit uses the installed Azure CLI, AWS CLI v2,
`jq`, and Caddy. Run a script with `--help`; the full guide is in
`scripts/ccf-dns/README.md` in the repository. For example:

```bash
/opt/csk-dns-toolkit/sync-public-records.sh dns \
  --resource-group dns-rg \
  --zone-name ccf.example.com \
  --prefix ccf \
  --endpoint-ip 192.0.2.10 \
  --dry-run
```

The bootstrap readiness extension checks that every installed DNS shell script
is executable and passes `bash -n`. The VM custom-data size precondition
includes the entire optional toolkit payload, so plans fail rather than
submitting an oversized Azure custom-data value.

The script writes persistent output to
`/var/log/csk-admin-vm-bootstrap.log` and completion/failure markers under
`/var/lib/csk-admin-bootstrap/`. The Azure Custom Script extension waits for
cloud-init and verifies the marker and installed commands, so Terraform apply
does not report successful bootstrap before readiness checks pass. This check
uses the Azure VM Agent and does not require SSH. Interactive Bash sessions
activate the shared `/opt/csk-venv`; the `csk` group allows the admin user to
use and update it. To inspect after apply, connect through Azure Bastion or
approved SSH and run `sudo less /var/log/csk-admin-vm-bootstrap.log`.
Azure custom data is immutable after VM creation, so enabling or disabling
bootstrap on an existing admin VM can force replacement; review the plan
carefully and protect any data on that VM before applying.

### Optional remote state configuration

Without a backend file, Terraform uses local state. For an approved existing
Azure state account/container, create and edit the actual backend source:

```bash
cp backend.tf.example backend.tf
vi backend.tf
```

Verify backend arguments `resource_group_name`, `storage_account_name`,
`container_name`, `key`, and `use_azuread_auth`. Replace
`replacewithstateaccount` and all example names; choose a state key that will not
collide with another deployment. These are backend settings, **not** root tfvars
parameters. The state account/container must exist before initialization; the
optional downstream storage module cannot bootstrap this backend. Authorize
backend data-plane access separately from resource management permissions.
Do not add secrets or access keys to `backend.tf` (it is not gitignored).
Backend authentication is independent of provider input variables, and backend
metadata is cached under `.terraform/`. Coordinate any existing-state migration;
do not blindly reinitialize against a different account/key or use `-force-copy`.

### Safe checks and run order

For repository-only checks without Azure login, provisioning, or backend access:

```bash
terraform fmt -check -recursive
terraform init -backend=false -input=false
terraform validate -no-color
terraform test -no-color
./scripts/check-repository.sh
```

These are the existing CI checks (`make init` followed by `make check` is the
Makefile equivalent). The tests use mocked providers; do not replace them with
an unreviewed real apply. Initialization downloads modules/providers and writes
local metadata but does not provision resources. `validate` and mocked tests do
not load `terraform.tfvars.dev` as a deployment plan, prove Azure permissions,
check resource availability, or verify a real hosted CCF API.

For an actual deployment, first complete the checklists, authentication, and
optional backend setup. Then follow this sequence in the same terminal:

```bash
terraform init -input=false
terraform workspace select dev || terraform workspace new dev
terraform workspace show
terraform validate -no-color
terraform plan -var-file=terraform.tfvars.dev
```

After a backend-free check, normal `terraform init` must initialize the real
backend before a deployment. Verify the shown workspace and Azure subscription;
`dev` is an example state environment, not an automatic configuration selector.
A plan contacts Azure and can expose sensitive metadata: review it privately,
including role scopes, deletions, costs, and local secret files. Stop on errors.
Only after approval run `terraform apply -var-file=terraform.tfvars.dev` and
review its confirmation plan again; do not add `-auto-approve`. After changing
any configuration, repeat validation and plan. This guide's repository-only
checks do not require running plan or apply.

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
  Storage --> SA["Optional StorageV2\nblob / SMB Azure Files"]
  Storage --> NFS["Optional Premium FileStorage\nNFS + private endpoint"]
  DNS --> Zones["Optional public/private zones\nand parent delegation"]
  Identity --> Entra["Default Entra app + SP\nand client secret"]
  Identity --> RBAC["Default Contributor RBAC\nsubscription scope"]
  Root --> Artifacts["Non-secret prerequisites JSON\ncost assumptions\n0600 credential bundle"]
```

The root module coordinates dependencies and tagging. Feature implementations live in focused child modules under `modules/`; downstream tools consume root outputs and the generated JSON rather than child-module internals.

## Resource behavior and dependencies

| Feature | Default | Dependencies and behavior |
|---|---:|---|
| Resource group | Create | Set `create_resource_group = false` and provide its name to reuse |
| VNet | Create | Set `create_vnet = false` and provide `existing_vnet_name` in the selected resource group |
| Private subnets | Two | Every entry sets exactly one of `address_prefixes` or `existing_id` |
| Public subnets | One | Azure NAT does not require one; public ingress still requires a public IP or load balancer and appropriate NSG rules |
| NSGs | Create/associate | `manage_subnet_nsg_associations = false` leaves private associations unmanaged; public ingress CIDRs still require a managed public association |
| NAT Gateway | On | Attaches to every configured private subnet |
| Azure Bastion | Off | Creates `AzureBastionSubnet` from `azure_bastion_subnet_cidr` and a Standard public IP |
| Admin VM | On | Generates an SSH key unless a public key is supplied; bootstrap installs the toolchain and gates apply on cloud-init readiness |
| Admin public IP | On | Requires non-empty `admin_source_cidrs`; private/Bastion access is an alternative |
| Storage | On | StorageV2, ZRS, TLS 1.2, no anonymous nested-item access |
| CCF shared filesystem | On | Separate Premium FileStorage NFS share, private endpoint, and `privatelink.file.core.windows.net` DNS integration; required when CCF projects share a filesystem |
| Storage firewall | Open Azure network by default | Set `storage_allowed_subnet_keys` to switch default action to Deny and allow selected service-endpoint subnets |
| Public DNS | On | Requires an owned base domain or explicit name; parent NS delegation is on by default |
| Private DNS | On | Derives the application zone or uses explicit names and links them to the selected VNet. The NFS private endpoint DNS zone is independent. |
| DNS record synchronization | Manual | `scripts/ccf-dns/` uses operator-supplied public/private IPs and exact zone/resource-group names; dry-run first and do not overlap Terraform record ownership |
| Caddy reverse proxy | Manual | Generates CCF/AWC snippets with upstream TLS verification by default; live output validates before reload |
| Workload identity | Create | Creates an Entra app/service principal and client secret; defaults to Contributor plus Storage Blob Data Contributor at subscription scope |
| Local Azure credential bundle | Write | Writes the generated workload secret to a mode-0600 gitignored file; set all three credential switches false to opt out |
| Hosted CCF interface | Off | Validation/manual handoff only; no unverified HTTP request |

## Naming and tags

`prefix` is validated once and drives every module-created default name. Explicit overrides are preserved for resource group, VNet, subnet `name`, storage account/container/share, Entra application display name, and generated secret display name.

| Resource | Prefix-derived default |
|---|---|
| Resource group | `<prefix>-awc-prereqs-rg` |
| VNet | `<prefix>-awc-vnet` |
| Private/public subnet | `<prefix>-awc-<subnet-map-key>-snet` |
| Private/public NSG | `<prefix>-awc-private-nsg`, `<prefix>-awc-public-nsg` |
| NAT Gateway/public IP | `<prefix>-awc-nat`, `<prefix>-awc-nat-pip` |
| Azure Bastion/public IP | `<prefix>-bastion`, `<prefix>-bastion-pip` |
| Admin VM/NIC/public IP | `<prefix>-admin-vm`, `<prefix>-admin-nic`, `<prefix>-admin-pip` |
| Storage account | normalized `<prefix><8-char-subscription-hash>`, truncated to 24 characters |
| Blob container/file share | `<prefix>-ccf-artifacts`, `<prefix>-ccf-data` |
| Private DNS VNet link | `<prefix>-<8-char-zone-hash>-link` |
| Entra app/password display | `<prefix>-csk-workload`, `<prefix>-terraform-managed` |
| Artifacts | `<prefix>-csk-prereqs.json`, `<prefix>-cost-assumptions.txt`, `<prefix>-azure-credentials.json` |

For existing deployments using the previous `<prefix>-awc-rg` default, set
`resource_group_name` to the actual existing name before planning and keep
`create_resource_group` unchanged. Otherwise Terraform can plan to replace the
group and dependent resources, with potential data loss. Back up state and data,
review the entire plan, and plan any migration separately; this is not an
in-place rename. See the [migration note](README-operational-reference.md#prefix-driven-naming).

DNS zone names derive from an operator-supplied owned base domain unless explicitly overridden; Route 53 parent delegation is enabled by default. Existing resource IDs retain their existing names. Common tags include `Prefix=<prefix>` and `Deployment=<prefix>-csk-prereqs` in addition to owner, environment, workload, and Terraform management tags.

Changing an existing deployment to these defaults can replace the resource
group, VNet, subnets, and dependent resources. Subnet map keys are Terraform
`for_each` instance keys; changing `workers-1`/`workers-2` to
`private-1`/`private-2` changes their state addresses as well. Back up state and
data and review the full plan before applying; do not apply unexpected
destruction. Explicit resource and subnet names remain supported.

The optional [Azure DNS and Caddy toolkit](../scripts/ccf-dns/README.md) syncs
public and private A records only after explicit operator input. It does not
discover or create endpoints, zones, or delegation. Review the toolkit's
ownership, permission, and Caddy validation guidance before any write.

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

The private NSG has no inbound allow rule by default. Add only the ports and sources required by the approved CSK/CCF architecture. Azure platform default NSG rules still apply. The default public NSG allows SSH from `admin_source_cidrs`; review those sources before applying.

Zone-redundant NAT public IPs may not be supported in every region/offer. If deployment policy requires regional zone selection, adapt `modules/network` to an approved zone set before apply.

## Storage

The StorageV2 account is intended for downstream artifacts or shared data, not Terraform state. It uses HTTPS-only traffic, TLS 1.2, ZRS, private blob containers, and disabled anonymous nested-item access. Shared keys remain enabled because downstream CCF/AWC integration requirements vary; disable them only after confirming Entra-only support.

Storage access keys are not outputs. Use a separate, reviewed secret-delivery workflow if a downstream product contract requires them.

The CCF shared filesystem is not the StorageV2/SMB share. It uses a
dedicated Premium `FileStorage` account and NFS Azure Files share in the VNet's
region, accessed through a private endpoint and private DNS. NFS requires
`privatelink.file.core.windows.net` resolution and TCP 2049 reachability from
the workload subnets. NAT does not provide a route to Cloudera's internal
network; configure approved hub/VPN/route integration separately. See the
[CCF Azure prerequisites runbook](ccf-azure-prerequisites-runbook.md).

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
terraform plan \
  -var-file=terraform.tfvars.dev \
  -var='azure_authentication_mode=service_principal'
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

CCF requires the downstream workload service principal to hold subscription-scope Contributor. The separate Terraform execution identity needs approved permissions to create Entra applications, service principals, and secrets, and to create subscription role assignments. Contributor alone cannot create role assignments; the provisioner needs Owner, User Access Administrator, Role Based Access Control Administrator, or equivalent custom permissions. These Azure RBAC permissions do not grant Microsoft Graph/Entra directory permissions. If PIM is enabled, activate the required subscription role before provisioning.

The generated workload identity defaults to `workload_identity_role_names = ["Contributor", "Storage Blob Data Contributor"]`. An empty `workload_identity_scope` resolves to `/subscriptions/<azure_subscription_id>`, as required for CCF resource management. Contributor manages Azure resources but does not grant role-assignment permissions or blob data access. Storage Blob Data Contributor adds the built-in blob `read`, `write`, and `delete` data actions, plus `add/action` and `move/action`. These cover `Put Block`, `Put Block List`, `Get Block List`, and container blob listing.

Azure block blobs do not expose an S3-style `ListBucketMultipartUploads` action or upload-ID resource. `List Blobs` with `include=uncommittedblobs` enumerates blob names that have staged blocks; `Get Block List` then returns committed, uncommitted, or all block IDs for a specific blob. Blocks are committed with `Put Block List`. Uncommitted blocks omitted from a commit, replaced by `Put Blob`, or inactive for a week are garbage collected rather than aborted through a distinct permission.

The subscription-scope Contributor assignment is the stated CCF requirement, not a least-privilege recommendation for arbitrary workloads. Use a narrower role set/scope only if verified with the actual product contract. A storage-only identity can select only Storage Blob Data Contributor and set the shared `workload_identity_scope` to the target storage account or container; separately scoped management roles must be assigned outside this module. Set `workload_identity_role_names = []` to create the identity/secret without any Azure RBAC assignment.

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
    { "name": "Contributor", "scope": "/subscriptions/..." }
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
public_subnets                   = {}
create_admin_vm                  = false
admin_vm_public_ip               = false
bootstrap_admin_vm               = false
install_admin_vm_dns_toolkit     = false
nfs_private_endpoint_subnet_key  = "workers-b"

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

The GitHub Actions workflow authenticates to no Azure subscription; it initializes providers with `-backend=false`, validates syntax/provider schemas, and uses mocked providers to test secretless Azure CLI inputs, service-principal selection, default Contributor plus Storage Blob Data Contributor subscription scope, explicit empty roles, a narrower resource-group override, and complete credential opt-out without creating credentials or writing a real bundle. Real plans belong in an environment-specific pipeline using OIDC or secret-manager-backed service-principal credentials.

`terraform-docs` markers are intentionally omitted from this prose reference. Run `terraform-docs .` for generated input/output tables or enable the configured pre-commit hook when a generated reference section is added.
