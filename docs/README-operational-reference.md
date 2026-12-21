# Azure CSK, CCF, and AWC operational reference

This detailed reference preserves the original operating guidance. Run commands
from the repository root; start with the [main runbook](../README.md).

Production-oriented Terraform for the Microsoft Azure infrastructure needed before deploying Cloudera CSK, self-managed CCF, and AWC. It is the Azure peer to the AWS prerequisites deployer, using Azure-native networking, identity, DNS, storage, and administration resources.

Cross-check the current official [Anywhere Cloud infrastructure overview](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-setting-up-infrastructure-overview.html), [Azure infrastructure requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-azure-azure-requirements.html), and [CCF preparation for Anywhere Cloud](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-preparing-ccf-for-awc.html). Also review the underlying [CCF non-air-gapped prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-prerequisites-for-installing-cloudera-cloud-factory.html) and [CSK cluster requirements for air-gapped CCF](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-ag-cloudera-service-for-kubernetes-cluster-for-cloudera-cloud-factory.html). This deployer does not satisfy every requirement; confirm current product and cloud support with Cloudera.

The default deployment includes a VNet with two private subnets and one public-facing subnet, NSGs, NAT Gateway, a public admin VM with bootstrap tools, blob storage, a Premium NFS Azure Files share with private endpoint and private DNS integration, public and VNet-linked private application DNS zones, and an Entra workload identity with subscription-scoped `Contributor` and `Storage Blob Data Contributor`. Azure Bastion and hosted CCF registration remain optional.

**Before planning:** review the default Cloudera VPN source CIDRs in `terraform.tfvars.dev`. Terraform generates a 4096-bit RSA SSH key unless you supply a public key. The default VM, public IPs, NAT Gateway, Premium NFS provisioned capacity, storage and DNS incur charges. Existing installations must review their plan carefully: updated defaults can create resources, change network associations, and alter exposure. Existing tfvars values override new defaults.

**Naming migration:** default resource group, VNet, subnet, NSG and NAT names
now use `<prefix>-awc-*`. Changing names or subnet map keys in an existing
deployment can replace resources, including the resource group and dependent
infrastructure. Review the full plan and back up state and data before applying;
do not apply an unexpected destroy/recreate plan.

For an existing minimal deployment, preserve the old behavior explicitly before
upgrading: set `public_subnets = {}`, `enable_nat_gateway = false`,
`create_admin_vm = false`, `admin_vm_public_ip = false`,
`bootstrap_admin_vm = false`, `install_admin_vm_dns_toolkit = false`,
`create_storage_account = false`, `create_nfs_file_share = false`,
`create_public_dns_zone = false`, `create_parent_dns_delegation = false`, and
`create_private_dns_zones = false`.
Choose the features to enable after reviewing the plan and costs.

## Contents

- [Architecture at a glance](#architecture-at-a-glance)
- [Quick start](#quick-start)
- [Deployment models](#deployment-models)
- [Prefix-driven naming](#prefix-driven-naming)
- [Azure credentials and RBAC](#azure-credentials-and-rbac)
- [Default local credential bundle](#default-local-credential-bundle)
- [Hosted/managed CCF registration](#hostedmanaged-ccf-registration)
- [Outputs and artifacts](#outputs-and-artifacts)
- [Grafana dashboards](#grafana-dashboards)
- [Azure DNS and Caddy toolkit](#azure-dns-and-caddy-toolkit)
- [Route 53 DNS access](#route-53-dns-access)
- [CCF Azure prerequisites runbook](ccf-azure-prerequisites-runbook.md)
- [Changelog](../CHANGELOG.md)
- [Development](#development)

## Architecture at a glance

The diagram shows optional features as conditional handoffs, not a required
deployment shape. Downstream CSK and CCF workloads are outside this repository.

```mermaid
flowchart LR
    Operator["Operator / CI"] --> Terraform["Terraform root"]
    Terraform --> ResourceGroup["Resource group<br/>create or reuse"]
    Terraform --> Network["Network module"]
    Terraform --> Admin["Admin VM<br/>optional Azure Bastion"]
    Terraform --> Storage["StorageV2<br/>blob / optional SMB Azure Files"]
    Terraform --> NFS["Premium FileStorage<br/>NFS share + private endpoint"]
    Terraform -.-> DNS["Optional Azure DNS<br/>application zones"]
    Terraform -.-> Identity["Default Entra workload identity<br/>and Azure RBAC"]
    Terraform -.-> Registration["Optional hosted CCF handoff"]
    Terraform -.-> Artifacts["Prerequisites JSON<br/>cost assumptions<br/>0600 credential bundle"]

    subgraph Azure["Azure resource group"]
        VNet["New or existing VNet"]
        Private["Private subnets and NSG"]
        Public["Public-facing subnet"]
        NAT["NAT Gateway"]
        Bastion["Optional Azure Bastion"]
        VM["Ubuntu admin VM"]
        StorageAccount["Blob storage account"]
        Entra["Application and service principal"]
    end
    Network --> VNet
    VNet --> Private
    VNet -.-> Public
    Private -.-> NAT
    Admin -.-> Bastion
    Admin -.-> VM
    Storage --> StorageAccount
    Identity --> Entra
```

## Quick start

Prerequisites:

- Terraform `>= 1.9`
- Azure CLI with an authenticated account (`az login`)
- An active Azure subscription
- The signed-in user must have sufficient Azure RBAC and Microsoft Graph/Entra permission to create the default resources, application, service principal, password, and role assignment
- Reviewed admin source CIDRs; application DNS requires an owned base domain and DNS custom-role and role-assignment permissions

Default interactive authentication requires no deployment app ID or secret:

```bash
az login
az account set --subscription "<subscription-id-or-name>"

# AzureRM v4 requires an explicit target subscription. This is the closest
# Azure equivalent to exporting credentials from an AWS CLI profile; the
# actual access token stays in the Azure CLI cache and is refreshed by az.
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"

cp terraform.tfvars.sample terraform.tfvars.dev
vi terraform.tfvars.dev
# Review the pre-run checklist linked below before continuing.

terraform fmt -check -recursive
terraform init
terraform validate
terraform workspace select dev || terraform workspace new dev
terraform plan -var-file=terraform.tfvars.dev
# Only after reviewing and approving the plan:
terraform apply -var-file=terraform.tfvars.dev
```

In `vi`, press `i` to edit, then `Esc` and `:wq` followed by Enter to save
and quit; use `Esc`, `:q!`, Enter to discard edits. Review the
[configuration and pre-run checklists](README-full-reference.md#configuration-and-pre-run-checklists)
for the exact required, optional, and conditional parameters, backend setup,
and safe local checks. This repository uses Terraform variable files, not a
`.env` file: `terraform.tfvars.dev` is loaded only with `-var-file`.

### YAML input and reviewed saved plan

Alternatively, edit the tracked [`terraform-inputs.yaml.sample`](../terraform-inputs.yaml.sample):

```bash
cp terraform-inputs.yaml.sample terraform-inputs.demo.yaml
chmod 600 terraform-inputs.demo.yaml
vi terraform-inputs.demo.yaml       # Set prefix: demo and the required values.
terraform init
terraform workspace select demo    # Create it explicitly only for a new deployment.
make plan PREFIX=demo YAML_CONFIG=terraform-inputs.demo.yaml PLAN_FILE=demo.tfplan
terraform show demo.tfplan         # Review all changes before proceeding.
make apply PREFIX=demo PLAN_FILE=demo.tfplan
```

`make plan` requires a new `.tfplan` path and a current workspace matching the
YAML prefix; it never creates or selects a workspace. `make apply` accepts only
the saved plan, checks its prefix and current workspace, and does not reread the
YAML. Planning refuses `terraform.tfvars`, `terraform.tfvars.json`, and
`*.auto.tfvars[.json]` files; move them out of the root before using YAML.
Terraform's `TF_VAR_*` environment variables still supply omitted values:
audit them before planning and use them for secrets. The workflow rejects
`TF_CLI_ARGS*` overrides. It blocks planned destruction, replacement or
forgetting of the admin VM, its NIC or public IP, or the public subnet NSG
association, including refresh drift that would recreate one of them. It also
blocks changes or unknowns to the VM's NIC attachment, NIC IP configuration,
public-IP identity, or subnet NSG association, while permitting removal of the
dedicated HTTP ASG and its NIC membership. The check is conservative: review
and resolve blocked or unknown entry-point changes separately. It does not
block all in-place updates or protect direct Terraform commands.
Review the entire plan, including effective variable values, before applying.
YAML is converted using Terraform itself, with no YAML package dependency.
YAML copies and saved plans may contain sensitive values: protect and do not
commit them. The conversion uses a mode-0600 temporary file. Failed plans
remove the empty reserved output; inspect any nonempty output before retrying.

`azure_authentication_mode = "azure_cli"` is the default. The providers discover the tenant and current identity from `az login`; Terraform exports the effective subscription and tenant IDs to non-secret metadata. There is no need to copy the temporary token returned by `az account get-access-token`.

If output still shows `00000000-...`, remove legacy `azure_subscription_id`, `azure_tenant_id`, and `azure_client_id` placeholder lines from every loaded `terraform.tfvars`, `*.auto.tfvars`, or explicit `-var-file`. `ARM_*` variables configure the providers; they do not override `TF_VAR_*`/tfvars values. Current validation rejects all-zero UUID placeholders, and `azure_cli` mode always derives effective IDs from `azurerm_client_config`.

For unattended automation, set `azure_authentication_mode = "service_principal"` and use `ARM_SUBSCRIPTION_ID`, `ARM_TENANT_ID`, `ARM_CLIENT_ID`, and `ARM_CLIENT_SECRET`. Do not put the secret in tfvars. Prefer OIDC/workload federation over a long-lived deployment secret when the execution platform supports it.

### Secret export runbook

Keep non-secret feature configuration in `terraform.tfvars.dev`. Export Azure
deployment and CCF robot secrets separately in the same terminal. Route 53
credentials may instead be supplied in protected, untracked tfvars as described
under [prefix-driven naming](#prefix-driven-naming).

**Azure CLI mode (default): no deployment secret is exported**

```bash
az login
az account set --subscription "<subscription-id-or-name>"
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
terraform plan -var-file=terraform.tfvars.dev
```

**Service-principal mode: export the deployment secret separately**

```bash
export ARM_SUBSCRIPTION_ID="<subscription-id>"
export ARM_TENANT_ID="<tenant-id>"
export ARM_CLIENT_ID="<deployment-app-client-id>"

# Read without echoing or storing the value in shell history.
read -rsp "Azure deployment client secret: " ARM_CLIENT_SECRET
echo
export ARM_CLIENT_SECRET

terraform plan \
  -var-file=terraform.tfvars.dev \
  -var='azure_authentication_mode=service_principal'
```

In CI, map `ARM_CLIENT_SECRET` from the platform secret store rather than using `read`. Do not place `azure_client_secret` in `.dev`, `*.auto.tfvars`, a command-line `-var`, or committed workflow YAML.

**Hosted CCF only:** when `enable_hosted_ccf_registration = true`, export its separate robot credentials as sensitive Terraform variables:

```bash
read -rsp "CCF robot access key: " TF_VAR_ccf_robot_access_key
echo
export TF_VAR_ccf_robot_access_key

read -rsp "CCF robot secret key: " TF_VAR_ccf_robot_secret_key
echo
export TF_VAR_ccf_robot_secret_key
```

These robot values are unrelated to Azure provider authentication and are never included in the generated Azure credential bundle. The downstream workload client secret is generated by Terraform, so there is no `TF_VAR` secret to export for it.

## Deployment models

| Model | Important settings |
|---|---|
| Private, routed by enterprise network | Disable NAT, the public admin VM and public subnet; add corporate routes outside this module |
| Private with Azure-managed egress | NAT Gateway is enabled by default for private subnets |
| Public admin VM | Default; a private key is generated unless `admin_ssh_public_key` is provided; review `admin_source_cidrs` |
| Azure Bastion administration | `create_azure_bastion = true`, `create_admin_vm = true`; VM may stay private |
| Existing resource group/VNet/subnets | Disable create flags and supply names/`existing_id` values |

Example existing-resource entry:

```hcl
create_resource_group = false
resource_group_name   = "shared-platform-rg"
create_vnet           = false
existing_vnet_name    = "shared-hub-vnet"
existing_vnet_resource_group_name = "shared-network-rg"
public_subnets = {}
enable_nat_gateway = false
create_admin_vm = false
admin_vm_public_ip = false
bootstrap_admin_vm = false
install_admin_vm_dns_toolkit = false
nfs_private_endpoint_subnet_key = "workers"

private_subnets = {
  workers = {
    existing_id = "/subscriptions/.../resourceGroups/.../providers/Microsoft.Network/virtualNetworks/shared-hub-vnet/subnets/workers"
  }
  workers-2 = {
    existing_id = "/subscriptions/.../resourceGroups/.../providers/Microsoft.Network/virtualNetworks/shared-hub-vnet/subnets/workers-2"
  }
}
```

Set `manage_subnet_nsg_associations = false` when reused subnets have centrally managed NSGs. Terraform cannot attach two NSGs to one subnet. With nonempty `public_ingress_cidrs`, Terraform still manages the public subnet association; a conflicting existing NSG blocks the operation and requires an explicit ownership decision. Configure at least two actual subnets for CCF and supply their full IDs. NAT does not provide routes to the internal Cloudera network.

The default public NSG permits SSH and HTTPS from the four configured Cloudera
VPN gateway CIDRs; override `admin_source_cidrs` for your environment. Both
`bastion_enable_http` and `bastion_http01_enabled` default to false.
The first allows admin VM TCP 80 from trusted `admin_source_cidrs`; the second
allows public IPv4 TCP 80 for HTTP-01. They are independent of each other and
of application ingress and application HTTP-01. HTTP-01 needs a separately
configured responder; the rule does not configure Caddy or issue certificates.
The admin VM must be in a public subnet with a managed public NSG association;
public HTTP-01 also requires its public IP. IPv6 source rules are created for
trusted IPv6 CIDRs, but the managed admin NIC and public IP are IPv4-only, so
they do not provide IPv6 connectivity.

The HTTP rules target a dedicated application security group (ASG), not every
workload in the shared public NSG. Enabling either flag creates the ASG and
associates the admin VM NIC; disabling the last removes them. The provider
updates the existing NIC to change ASG membership; plan shows no NIC or VM
replacement, but live connectivity effects cannot be guaranteed. Review the
plan before applying. A privileged out-of-band attachment of another NIC to
the ASG would expose that NIC to the same rules; restrict ASG join permissions
and monitor membership separately. AzureRM's NIC association implementation
merges existing ASGs across IPv4 configurations, so investigate unexpected
multiple IPv4 configurations or association drift before applying. Azure
Bastion, the separate managed service, is not modified.

Set `public_ingress_cidrs` to an explicit list of approved IPv4 and/or IPv6
CIDRs to add inbound rules allowing **all IP protocols and all ports** to
every subnet using the managed public NSG, including SSH, HTTP, HTTPS and
Kubernetes NLB ports. This is broader than `admin_source_cidrs`; only supply
trusted ranges. Unrestricted IPv4 and IPv6 `/0` networks are rejected in
`public_ingress_cidrs`, `admin_source_cidrs`, and private inbound Allow rule
sources; protective Deny rules may use `/0`. This does not prevent wildcard
`*` or Azure service tags such as `Internet` in private Allow rules, which can
bypass the bastion HTTP restrictions. Review existing and new private rules
separately. See the [security review](security-audit.md) for
its scope and remaining risks. The default empty list adds no rule. NIC NSGs
and other network controls still apply. Nonempty ingress CIDRs cause Terraform
to manage the public NSG associations even when `manage_subnet_nsg_associations = false`;
the private associations remain unmanaged in that mode. Terraform does not
silently replace an existing different NSG. A pre-existing association to the
same NSG must be explicitly imported before Terraform can own it. Public
associations use `prevent_destroy`: when removing the final public ingress CIDR
with `manage_subnet_nsg_associations = false`, set
`retain_public_nsg_associations = true` to retain the public association without
claiming private associations. Otherwise Terraform blocks the plan instead of
detaching the NSG. Setting `manage_subnet_nsg_associations = true` also retains
the public association, but additionally manages private associations and may
require explicit ownership coordination. `prevent_destroy` also blocks normal
destruction or replacement of a managed public association; explicitly
coordinate any intentional decommissioning or ownership transfer. It does not
protect resources after their configuration is removed. Changes to externally
managed associations require separate operator coordination. Azure's association resource cannot protect
against an external NSG change between a plan and an apply or destroy; check
the current association and coordinate exclusive ownership first. Switching
`manage_subnet_nsg_associations` from true to false also plans to remove any
private associations already owned by this Terraform state.

For private NSG rules, a single service-tag-like source (for example
`AzureLoadBalancer` or `Storage.WestUS`) is sent to Azure as
`source_address_prefix`; CIDR lists retain `source_address_prefixes`. Mixed
tag/CIDR or multi-tag lists are not converted: AzureRM does not support service
tags in the plural field, so use separate rules. Existing tag-based rules may
plan an in-place NSG update; review access impact before applying.

### Deliberate full teardown

The public association guard intentionally blocks an ordinary `terraform
destroy`. Only after separately authorizing **destruction of the admin VM and
other managed resources**, use the temporary override below in an exclusive
checkout. It disables the guard for every plan while present; stop concurrent
operations and never use it for routine ingress changes. Check the subscription,
backend, workspace, state, and variable file first. The YAML apply guard also
blocks this destructive plan, so this procedure uses Terraform directly.

```bash
test ! -e modules/network/teardown_override.tf &&
  test ! -L modules/network/teardown_override.tf &&
  cp docs/public-nsg-destroy-override.tf.example modules/network/teardown_override.tf &&
  terraform plan -destroy -var-file=terraform.tfvars.dev -out=decommission.tfplan &&
  terraform show decommission.tfplan
# Only after reviewing and explicitly approving the entire destruction:
terraform apply decommission.tfplan
```

Whether planning or applying succeeds, fails, or is cancelled, immediately
remove `modules/network/teardown_override.tf`. If cancelling, also securely
remove the saved plan: it remains destructive even after the override is removed.
Do not continue with ordinary plans until the override is gone. Destroying
managed resources may delete persistent data; separately coordinate external
resources and association ownership. The override has been checked with mocked
state only; no live Azure teardown was performed.

The NFS share is private: permitting access from `public_ingress_cidrs` requires
an existing private route (VPN, ExpressRoute or peering), private DNS and an
externally managed rule allowing TCP 2049 to the NFS private endpoint. If an
NSG is to filter that endpoint, its subnet must have private-endpoint NSG
network policies enabled. This configuration does not modify externally managed
NFS subnet NSGs or policies and does not create a public NFS route.

## Prefix-driven naming

One validated lowercase `prefix` drives all default names and the `Prefix`/`Deployment` tags. Explicit name variables and subnet `name` fields remain authoritative.

| Surface | Default pattern |
|---|---|
| Resource group / VNet | `<prefix>-awc-prereqs-rg` / `<prefix>-awc-vnet` |
| Subnets / NSGs | `<prefix>-awc-<map-key>-snet`, `<prefix>-awc-{private,public}-nsg` |
| NAT / public IP | `<prefix>-awc-nat`, `<prefix>-awc-nat-pip` |
| Bastion / admin VM | `<prefix>-bastion`, `<prefix>-admin-vm` and matching prefixed NIC/public IP |
| Storage account | normalized `<prefix><subscription-hash>` (3-24 lowercase alphanumeric) |
| Container / file share | `<prefix>-ccf-artifacts`, `<prefix>-ccf-data` |
| Entra application / secret label | `<prefix>-csk-workload`, `<prefix>-terraform-managed` |
| Local artifacts | `<prefix>-csk-prereqs.json`, `<prefix>-cost-assumptions.txt`, `<prefix>-azure-credentials.json` |
| Generated SSH private key | `<prefix>-azure-bastion-ssh-key.pem` in the Terraform execution directory |

**Existing deployments:** The previous default was `<prefix>-awc-rg`. Before
planning with this version, set `resource_group_name` to the actual existing
name (for example, `resource_group_name = "cskdemo-awc-rg"`). Keep
`create_resource_group` unchanged to retain Terraform's existing ownership.
Without that override, Terraform can plan to replace the resource group and
dependent resources, potentially destroying data; a reused group instead
requires its explicit name as before. Back up state and data and review the
entire plan. Changing the name is not an in-place rename or automatic
migration; plan any migration separately.

Public and private application zones default to `<prefix>.<base_dns_domain>`; set `base_dns_domain` to an owned domain, or supply explicit `public_dns_zone_name` and `private_dns_zone_names` overrides. Set either `create_public_dns_zone` or `create_private_dns_zones` to false to opt out independently. Private DNS link names use `<prefix>-<zone-hash>-link`. The `resource_names` output reports effective names.

Parent NS delegation is enabled by default using Route 53. Set
`parent_dns_zone_name` to the existing public parent zone. Provide credentials
for the intended AWS account in your protected, untracked tfvars file:

```hcl
route53_access_key_id     = "<access-key-id>"
route53_secret_access_key = "<secret-access-key>"
# route53_session_token   = "<session-token>" # temporary credentials only
```

Alternatively, export them as Terraform environment variables:

```bash
export TF_VAR_route53_access_key_id="$AWS_ACCESS_KEY_ID"
export TF_VAR_route53_secret_access_key="$AWS_SECRET_ACCESS_KEY"
# Also export TF_VAR_route53_session_token="$AWS_SESSION_TOKEN" for temporary credentials.
```

Both access key and secret are required when Route 53 delegation is enabled.
Use `route53_session_token` for temporary credentials. Never commit credentials.
Terraform plans, state and tfvars files may contain sensitive values and must
be protected.
Confirm the AWS credentials
identify the intended account; the named public parent must be unique in that
account. Existing NS records are not overwritten or adopted. For an Azure parent,
set `parent_dns_provider = "azure"` and supply `parent_dns_zone_name`,
`parent_dns_resource_group_name`, and a matching relative
`delegation_record_name` (normally the prefix); AWS credentials are then not
required. Set `create_parent_dns_delegation = false` for manual delegation or
when public zone creation is disabled. Existing deployments that previously
relied on delegation being disabled should explicitly set it to false before
upgrading. Review ownership and the plan before enabling delegation; do not
import existing records without an approved ownership transfer.
Existing Azure-parent delegation users must explicitly set
`parent_dns_provider = "azure"` to preserve their current delegation; otherwise
the new default changes the provider and can remove the Azure NS record.
Inspect existing parent NS and DNSSEC DS records before delegating: a stale DS
record can prevent resolution even when the new NS record is correct.

**DNS migration:** Existing deployments that used the former derived name
`ccfazure.<prefix>.<base_dns_domain>` must explicitly set
`public_dns_zone_name` and `private_dns_zone_names` to their existing zone
names before planning to preserve them. Otherwise Terraform plans to replace
the public zone and remove the old private zone and link while creating new
ones. This can delete records and interrupt resolution; delegation, downstream
references, DNS permissions, and consumers also need review. Back up state and
DNS records and plan a deliberate migration before applying any replacement.
Explicit existing overrides remain unchanged.

Using the same prefix and domain across cloud providers creates the same public
child name and collides at the parent NS delegation. Use distinct prefixes or
coordinate shared DNS ownership and delegation; do not independently manage
the same delegation from multiple Terraform states.

The private zone is authoritative within the linked VNet: it does not fall back to the public zone for missing records. Populate private records deliberately. Default-on zones and changes to their names may create or replace billable resources on existing deployments; review the plan before applying. Terraform owns the zones and VNet links, and destroy removes them and their records. Do not create a zone or delegation over existing DNS managed elsewhere without an explicit ownership migration.

When an Azure Files share is created, `storage_file_share_resource_group_name` and the prerequisites JSON's `storage.file_share_resource_group_name` identify its storage account's resource group. Both are null when no share is created.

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
read -rsp "Azure deployment client secret: " ARM_CLIENT_SECRET
echo
export ARM_CLIENT_SECRET

terraform plan \
  -var-file=terraform.tfvars.dev \
  -var='azure_authentication_mode=service_principal'
```

Create and authorize the deployment service principal before exporting its values. `Contributor` at subscription scope is the CCF requirement; it manages Azure resources but cannot create role assignments. The Terraform execution identity needs approved Entra permissions to create applications/service principals/secrets and `Owner`, `User Access Administrator`, or `Role Based Access Control Administrator` (or equivalent custom permissions) to assign roles at subscription scope.

### Portal workflow

1. Confirm the target subscription is active in **Subscriptions**. For local use, sign in with `az login`; an app registration is not required for provider authentication.
2. In **Microsoft Entra ID > App registrations**, create an application and record its application/client and directory/tenant IDs.
3. Create a client secret under **Certificates & secrets** and store the value immediately in a secret manager.
4. In the subscription, open **Access control (IAM)** and assign the Terraform deployment service principal `Contributor`. Separately authorize the human/automation identity running Terraform to create role assignments; `Contributor` alone is not sufficient for that operation.
5. Supply the subscription ID, tenant ID, client ID, and secret through environment variables.

Terraform outputs expose non-secret client/object IDs. By default, Terraform creates a separate downstream workload identity and writes its generated password to the sensitive local credential bundle. The password is also retained in Terraform state.

When no SSH public key is supplied, Terraform writes the generated private key
to `./<prefix>-azure-bastion-ssh-key.pem` with mode `0600`. The
`admin_ssh_key_file` and `admin_ssh_login_command` outputs, prerequisites JSON
and credential bundle include its path and login command. The private key
itself stays in the PEM file and Terraform state, not the credential bundle.
Protect the PEM and encrypted remote state, retain a secure backup, and never
commit them; Terraform manages the file lifecycle. Supplying
`admin_ssh_public_key` uses your existing key instead.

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

The workload identity defaults to the CCF-required `Contributor` plus `Storage Blob Data Contributor` at `/subscriptions/<azure_subscription_id>`. Contributor manages Azure resources but cannot assign roles; the blob role supplies the data-plane access used to stage blocks with `Put Block`, commit them with `Put Block List`, retrieve committed/uncommitted blocks with `Get Block List`, and enumerate uncommitted blobs with `List Blobs?include=uncommittedblobs`.

Azure has no S3-style `ListBucketMultipartUploads` permission or upload-ID resource. Block IDs are scoped to a blob: container listing can include blobs with uncommitted blocks, and the client then queries each known blob's block list. Uncommitted blocks omitted from a commit, overwritten by `Put Blob`, or left inactive for a week are garbage collected; there is no separate multipart-abort action to grant. For production least privilege, set `workload_identity_scope` to an approved resource ID and use the minimum product-verified role set. A storage-only identity can use only `Storage Blob Data Contributor` scoped to the target storage account or container; the module applies one shared scope to every selected role. Set the role list to `[]` to create credentials without an assignment. To disable identity and local secret generation entirely, set all three credential switches above to `false`.

The authenticated AzureAD principal is always set as an explicit owner of the created Entra application. This is required for reliable read/update/delete lifecycle operations when the deployer uses `Application.ReadWrite.OwnedBy`; creating an application does not make ownership safe to assume. Add break-glass or team-owned Entra object IDs with `workload_identity_additional_owner_object_ids`; the authenticated principal remains included and duplicates are removed. Application owners are separate from Azure subscription RBAC assignments.

### Intermittent Entra service-principal creation 403

The identity module waits `30s` between creating the Entra application and creating its service principal. This mitigates a known intermittent Microsoft Graph consistency/authorization convergence failure where a newly created local application is briefly rejected as not local, particularly with `Application.ReadWrite.OwnedBy` and workload identity federation. The module reuses the same application; it does not broaden permissions or create replacement applications. Override with `workload_identity_graph_propagation_delay` (`1m`, for example), or set `0s` to disable.

This delay is a deterministic workaround, not proof that Graph has converged. If the exact 403 persists:

1. Decode the Microsoft Graph access token and verify its `tid` equals the intended tenant.
2. Verify the application object's `appOwnerOrganizationId` equals that tenant.
3. Retry the same apply after 30 seconds, preserving the existing application in state.

Do not diagnose `servicePrincipalLockConfiguration` unless it is independently present—the module does not configure it. Do not broaden Graph permissions or recreate a new application on every retry. The explicit owner fixes lifecycle authorization after convergence; it does not eliminate Graph propagation time. See the tracked upstream reports [microsoftgraph/msgraph-bicep-types#324](https://github.com/microsoftgraph/msgraph-bicep-types/issues/324) and [Azure/azure-powershell#29530](https://github.com/Azure/azure-powershell/issues/29530).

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

For an offline, evidence-based Azure Retail Prices and Cost Management report,
see [cost reporting](cost-report.md). It is separate from the assumptions
artifact and does not create resources.

See [the full reference](README-full-reference.md) for feature dependencies, module layout, security decisions, and operating guidance.

The default admin VM bootstrap installs Azure CLI, AWS CLI v2, Docker, Podman with its `passt`/`pasta` rootless-networking helper, `make`, the pinned CSK toolchain, and Caddy on Ubuntu. APT retries transient downloads, skips optional package indexes/recommendations, and explicitly verifies `make` and `pasta` before continuing. Terraform waits for cloud-init and checks the installed tools through the Azure VM Custom Script extension; no SSH connection or cloud deployment credential is required. Bootstrap logs remain at `/var/log/csk-admin-vm-bootstrap.log`, and interactive shells activate `/opt/csk-venv`. The VM's system-assigned identity is available for a later `az login --identity` after you grant it the required Azure roles.

The enabled-by-default `install_admin_vm_dns_toolkit` installs the repository's Azure DNS/Caddy scripts under `/opt/csk-dns-toolkit`. The exact checked-out files are embedded in Azure custom data; the VM does not clone a repository or download toolkit scripts from unpinned URLs. Terraform includes the toolkit in its custom-data size validation.

## Grafana dashboards

The portable [Cloudera platform overview dashboard](../dashboards/grafana/README.md) covers Kubernetes health, alerts, and CPU and memory usage.

## Azure DNS and Caddy toolkit

The [Azure CCF/AWC DNS and Caddy scripts](../scripts/ccf-dns/README.md)
provide dry-run-first public/private A-record synchronization, CCF and AWC
hostname inventories, and validated Caddy snippet generation. Operators
explicitly provide endpoint addresses and zone/resource-group names; the Azure
scripts perform no endpoint or zone discovery and do not manage Terraform-owned
records. The toolkit also includes a separate Route 53 A-record sync command
for explicitly named AWS zones.

## Route 53 DNS access

The Azure root now manages Route 53 parent delegation by default as described
above. The separate [`route53-delegation`](../route53-delegation/README.md) root
remains available for an independent state. Never manage the same NS record
from both roots; existing separate-state users should disable root delegation
unless they deliberately transfer ownership.

The admin VM bootstrap installs AWS CLI v2. `scripts/ccf-dns/sync-route53-records.sh`
can synchronize the same CCF A-record inventory in an AWS hosted zone. Pass the
zone ID and domain explicitly; no zone discovery or DNS-zone provisioning is
performed. AWS credentials are supplied at runtime through the AWS CLI
credential chain and are never written to Terraform variables, state, VM user
data, or the Azure credential bundle.

For Azure zones, Terraform creates public/private custom RBAC roles limited to
zone reads and A-record reads/writes. It assigns them at the individual zones
created here and any additional zone resource IDs supplied through
`dns_public_zone_resource_ids` / `dns_private_zone_resource_ids`, for both the
workload identity and admin VM identity when those identities are enabled.
Existing-zone scopes must be in the active Azure subscription. The workload
identity's default subscription-scoped `Contributor` grant is broader than
these DNS-specific roles but cannot assign roles.

## Development

```bash
make fmt
make init
make validate
make check
```

CI runs `terraform fmt -check`, `terraform init -backend=false`, `terraform validate`, mocked Azure CLI/service-principal authentication plus default Contributor/Storage Blob Data Contributor subscription-scope and override tests, and repository secret/artifact checks. Pre-commit runs Terraform formatting, validation, and terraform-docs generation.
