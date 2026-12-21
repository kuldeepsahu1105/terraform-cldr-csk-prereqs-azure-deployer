# Cloudera Cloud Factory Azure prerequisites runbook

Use one of these three paths to prepare an Azure subscription before adding an
Azure cloud credential to Cloudera Cloud Factory (CCF): Terraform automation,
Azure portal, or Azure CLI. Each path covers the core CCF requirements: a
resource group, a VNet with two subnets, internet egress, an Entra application
and client secret with subscription-level Contributor, and a Premium
FileStorage NFS share behind a private endpoint. The Terraform default profile
also creates a public-facing subnet, jump VM and blob storage; application DNS
zones are optional. The portal and CLI examples focus on the core requirements.
CCF projects that share a
filesystem require the NFS share; Cloudera Data Services require shared storage.

The network path to Cloudera's internal services is environment-specific. The
examples create NAT internet egress but do not invent customer route tables,
VPNs, or hub peering. A network administrator must configure and verify the
approved route/peering path to the internal Cloudera network before use.

## Requirements and permissions

| Requirement | Provisioned by this repository / runbook |
|---|---|
| Dedicated deployment subscription | Select one subscription before running any path; do not share it with unrelated workloads. |
| Entra application, service principal, client secret | Terraform creates these by default. Portal and CLI paths have explicit app-registration steps. |
| Subscription-scope Contributor for CCF | Assigned to the workload service principal; Terraform also grants `Storage Blob Data Contributor` for its separate blob-artifact workflow. |
| Existing VNet and subnet selection | Each path creates or reuses a VNet with at least two subnets in the target region. CCF imports the VNet and requires at least one selected subnet. |
| Internal and internet connectivity | NAT Gateway provides internet egress in the examples. Configure customer-specific routes/peering to Cloudera's internal network separately. |
| Premium FileStorage NFS share and private endpoint | Terraform's `create_nfs_file_share` creates a dedicated FileStorage account, NFS share, private endpoint, and private DNS integration. |
| Provisioning permissions | The person or automation running setup needs permission to create resource groups, VNets/subnets, NAT and private endpoints, storage, and Entra applications/service principals/secrets. |
| Role-assignment permissions | The provisioner needs `Owner`, `User Access Administrator`, `Role Based Access Control Administrator`, or equivalent custom permissions at subscription scope to assign Contributor. Contributor by itself cannot create role assignments. |

If the subscription uses Privileged Identity Management (PIM), activate the
required subscription role before creating resources. Entra application
creation also requires an approved directory role or admin-consented Microsoft
Graph permissions; subscription Contributor does not grant those directory
permissions.

## Shared example inputs

The examples use the same network names and addresses. Change the CIDRs if they
overlap with on-premises, hub, peered, or Cloudera networks.

| Setting | Example |
|---|---|
| Prefix | `cskdemo` |
| Region | `eastus` |
| Resource group | `cskdemo-awc-prereqs-rg` |
| VNet | `cskdemo-awc-vnet`, `10.42.0.0/16` |
| Private subnet 1 | `cskdemo-awc-private-1-snet`, `10.42.1.0/24` |
| Private subnet 2 | `cskdemo-awc-private-2-snet`, `10.42.2.0/24` |
| Entra application | `cskdemo-csk-workload` |
| NFS share | `cskdemo-ccf-data`, 100 GiB |
| Private DNS zone | `privatelink.file.core.windows.net` |

Storage account names must be globally unique, lowercase, and 3-24 characters.
The CLI example derives a candidate from the subscription ID; check availability
and override it if already taken. Terraform derives a separate deterministic
name from the prefix and subscription.

## Path 1: Terraform automation

This repository is the repeatable automation path. It creates the workload
application and client secret, assigns subscription Contributor, and provisions
the network and NFS private endpoint. The Terraform execution identity needs
the permissions above; do not confuse it with the workload application CCF
will use.

1. Activate the required PIM role, sign in, and select the dedicated
   subscription:

   ```bash
   az login
   az account set --subscription "<dedicated-subscription-id>"
   export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
   az account show --query '{subscription:id,tenant:tenantId,name:name}' -o table
   ```

2. Copy `terraform.tfvars.sample` to a local, gitignored file and set the
   feature inputs:

   ```bash
   cp terraform.tfvars.sample terraform.tfvars.dev
   ```

   Add or update these values in `terraform.tfvars.dev`:

   ```hcl
   prefix   = "cskdemo"
   location = "eastus"

   private_subnets = {
     private-1 = {
       address_prefixes = ["10.42.1.0/24"]
     }
     private-2 = {
       address_prefixes = ["10.42.2.0/24"]
     }
   }

   enable_nat_gateway = true

   create_workload_identity        = true
   workload_identity_role_names    = ["Contributor", "Storage Blob Data Contributor"]
   workload_identity_scope         = ""
   create_workload_identity_secret = true
   write_local_azure_credentials   = true

   create_nfs_file_share            = true
   nfs_private_endpoint_subnet_key = "private-2"
   nfs_file_share_quota_gb          = 100
   ```

   For an existing deployment using the former `cskdemo-awc-rg` default,
   set `resource_group_name = "cskdemo-awc-rg"` and leave
   `create_resource_group` unchanged before planning. See the
   [migration warning](README-operational-reference.md#prefix-driven-naming).

   Review `admin_source_cidrs`. Set `base_dns_domain` to an owned domain for
   the default application DNS zones, or explicitly provide both zone names.
   Default Route 53 delegation also requires the parent zone name and AWS
   credentials; see the [delegation configuration](README-operational-reference.md#prefix-driven-naming).
   Set `create_parent_dns_delegation = false` if delegation is managed elsewhere.
   Leaving
   `admin_ssh_public_key` empty generates a private PEM in the execution
   directory; protect that file and Terraform state.
   The default profile includes a public jump VM, blob storage, and
   a billable NAT Gateway and Premium NFS share. Review the full plan and costs.
   The public subnet NSG permits SSH and HTTPS from `admin_source_cidrs` by
   default; the optional `public_ingress_cidrs` setting allows all IP protocols
   and ports from its own explicitly configured ranges.
   The independent `bastion_enable_http` and `bastion_http01_enabled` options
   default off and target only the admin VM ASG; see the README for their
   association, out-of-band drift, and IPv6 limitations.

   This feature creates a dedicated Premium `FileStorage` account using
   `Premium_LRS`, an NFS share, a private endpoint, and the
   `privatelink.file.core.windows.net` private DNS zone and VNet link. It is
   separate from `create_storage_account` / `create_file_share`, which create
   the StorageV2 blob account and optional SMB share.

   If your network team already manages the file private DNS zone, set
   `nfs_private_dns_zone_id` to its full Azure resource ID. The existing zone
   must already be linked to the selected VNet. For an existing VNet, set
   `create_vnet = false`, set `existing_vnet_name` and its resource group, and
   provide at least two private/public subnet entries with full resource IDs.
   Set `manage_subnet_nsg_associations = false` if another team owns those
   subnet associations. Nonempty `public_ingress_cidrs` still makes Terraform
   manage public associations, and a conflicting NSG must be resolved through
   an explicit ownership decision. To remove the final public ingress CIDR
   without managing private associations, set
   `retain_public_nsg_associations = true`; otherwise `prevent_destroy` blocks
   the public association's removal. It also blocks normal destruction or
   replacement, but cannot protect resources whose configuration is removed.
   Changing the association flag from true to false plans
   to remove private associations already managed in this state. Check current
   associations and coordinate ownership before apply or destroy; external
   changes between plan and apply or destroy are not protected. If the private
   endpoint subnet key differs, update `nfs_private_endpoint_subnet_key`.
   Access from `public_ingress_cidrs` to NFS requires an existing private route,
   private DNS, and externally managed access for TCP 2049. Enable subnet
   private-endpoint NSG network policies if that external NSG must filter the
   endpoint; this configuration does not modify those external controls.

3. Initialize, validate, and review the plan before applying:

   ```bash
   terraform fmt -check -recursive
   terraform init
   terraform validate
   terraform plan -var-file=terraform.tfvars.dev
   # Apply only after reviewing and approving the plan.
   terraform apply -var-file=terraform.tfvars.dev
   ```

   Use an encrypted, access-controlled remote state backend for production:
   Terraform state contains the generated client secret even when CLI output is
   redacted. By default, the local credential bundle is
   `./cskdemo-azure-credentials.json` with mode `0600`; transfer it through an
   approved secret channel and remove it from the execution host after handoff.
   The secret expires and must be rotated before expiry.

4. In CCF, add an Azure cloud credential using the tenant ID, subscription ID,
   client ID, and client secret from the protected bundle. Import the created
   VNet, select at least one subnet, and select the NFS share when shared
   storage is needed.

NAT Gateway is billable. It supplies outbound internet access only; it does not
create a route to Cloudera's internal network. Configure and verify the
organization's approved VNet peering, VPN, or route-table path separately.

## Path 2: Azure portal

Use the Azure portal when you need an operator-reviewed, manual setup. Use the
same example names and CIDRs from [Shared example inputs](#shared-example-inputs).

1. In **Subscriptions**, select the dedicated deployment subscription. If PIM
   is enabled, activate the required subscription role. Ask the cloud
   administrator to grant the operator resource-creation permissions, the
   approved Entra app-registration permissions, and subscription role-assignment
   permission.
2. In **Resource groups**, create `cskdemo-awc-prereqs-rg` in `eastus`.
3. In **Virtual networks**, create `cskdemo-awc-vnet` with address space
   `10.42.0.0/16` and two subnets: `cskdemo-awc-private-1-snet`
   (`10.42.1.0/24`) and `cskdemo-awc-private-2-snet` (`10.42.2.0/24`).
   Configure the approved route/peering to Cloudera's internal
   network. For internet egress, create a Standard NAT Gateway and associate it
   with both subnets, or use the organization's approved egress path.
4. In **Microsoft Entra ID > App registrations**, register a single-tenant
   application named `cskdemo-csk-workload`. Record the Application (client)
   ID and Directory (tenant) ID. Under **Certificates & secrets**, create a
   client secret and copy its **Value** immediately to an approved secret
   manager; it is displayed only once.
5. In **Subscriptions > Access control (IAM)**, add a role assignment for the
   application's service principal: **Contributor**, scoped to the subscription.
   The operator creating this assignment must have Owner, User Access
   Administrator, Role Based Access Control Administrator, or equivalent
   permission. The workload application itself does not need role-assignment
   permission. For parity with this repository's default blob-artifact workflow,
   also assign **Storage Blob Data Contributor**; this is not required by CCF
   itself, so prefer a narrower storage-account scope where possible.
6. In **Storage accounts**, create a storage account in the same region as the
   VNet. Select **Premium** performance, **FileStorage** account kind, and
   `Premium_LRS` (or `Premium_ZRS` if supported and required by the design).
   Disable **Secure transfer required** because NFS does not use TLS. Create a
   unique lowercase account name.
7. Open the account's **Data storage > File shares** page and create a 100-GiB
   share using **NFS** protocol. Do not select SMB; the separate StorageV2 SMB
   share does not satisfy CCF's NFS requirement.
8. Under **Security + networking > Networking**, create a private endpoint in
   the selected VNet and `cskdemo-awc-private-2-snet` subnet. Select the storage account and the
   `file` subresource. Attach a private DNS zone group for
   `privatelink.file.core.windows.net`, and link that zone to the VNet. Disable
   public network access after private endpoint connectivity is confirmed.
9. Verify the share and endpoint from a VM with the same routed VNet access.
   Confirm the account and share are in the VNet's region, DNS resolves the
   storage hostname to a private IP, and NFSv4.1 traffic on TCP 2049 is allowed.
10. In CCF, add the Azure credential with the app IDs and client secret. Turn
    on VNet Import, select the VNet and at least one subnet, then enable File
    Share and select the NFS share. Choose its resource group if it differs
    from the VNet's resource group.

## Path 3: Azure CLI

The following Bash commands create the same baseline in a fresh resource
group. Run them in one terminal with Azure CLI, Bash, and Python 3 installed.
The caller must have the permissions in [Requirements and
permissions](#requirements-and-permissions). Replace the subscription ID and
review the CIDRs before running.

```bash
set -euo pipefail
az login
SUBSCRIPTION_ID="<dedicated-subscription-id>"
az account set --subscription "$SUBSCRIPTION_ID"
TENANT_ID="$(az account show --query tenantId -o tsv)"

PREFIX="cskdemo"
LOCATION="eastus"
RESOURCE_GROUP="${PREFIX}-awc-prereqs-rg"
VNET="${PREFIX}-awc-vnet"
VNET_CIDR="10.42.0.0/16"
SUBNET1="${PREFIX}-awc-private-1-snet"
SUBNET1_CIDR="10.42.1.0/24"
SUBNET2="${PREFIX}-awc-private-2-snet"
SUBNET2_CIDR="10.42.2.0/24"
NAT_PIP="${PREFIX}-awc-nat-pip"
NAT_GATEWAY="${PREFIX}-awc-nat"
APP_NAME="${PREFIX}-csk-workload"
APP_SECRET_NAME="${PREFIX}-ccf-client-secret"
FILE_SHARE="${PREFIX}-ccf-data"
FILE_SHARE_QUOTA_GIB=100
PRIVATE_DNS_ZONE="privatelink.file.core.windows.net"
PRIVATE_ENDPOINT="${PREFIX}-ccf-files-pe"

SUBSCRIPTION_SUFFIX="$(printf '%s' "$SUBSCRIPTION_ID" | tr -d '-' | cut -c1-8)"
NFS_ACCOUNT="${PREFIX:0:12}nfs${SUBSCRIPTION_SUFFIX}"

# Verify the selected subscription and check that the generated account name is
# globally available. If unavailable, set NFS_ACCOUNT to another unique name.
az account show --query '{subscription:id,tenant:tenantId,name:name}' -o table
if [[ "$(az storage account check-name --name "$NFS_ACCOUNT" \
  --query nameAvailable -o tsv)" != "true" ]]; then
  echo "Storage account name is unavailable; choose a different NFS_ACCOUNT." >&2
  exit 1
fi
```

Create the resource group, two-subnet VNet, and internet egress:

```bash
az group create --name "$RESOURCE_GROUP" --location "$LOCATION" \
  --tags Workload=Cloudera-CSK-CCF-AWC Prefix="$PREFIX"

az network vnet create --resource-group "$RESOURCE_GROUP" --name "$VNET" \
  --location "$LOCATION" --address-prefixes "$VNET_CIDR" \
  --subnet-name "$SUBNET1" --subnet-prefixes "$SUBNET1_CIDR"
az network vnet subnet create --resource-group "$RESOURCE_GROUP" \
  --vnet-name "$VNET" --name "$SUBNET2" --address-prefixes "$SUBNET2_CIDR"

az network public-ip create --resource-group "$RESOURCE_GROUP" --name "$NAT_PIP" \
  --location "$LOCATION" --sku Standard --allocation-method Static
az network nat gateway create --resource-group "$RESOURCE_GROUP" \
  --name "$NAT_GATEWAY" --location "$LOCATION" --sku Standard \
  --public-ip-addresses "$NAT_PIP" --idle-timeout 10
az network vnet subnet update --resource-group "$RESOURCE_GROUP" \
  --vnet-name "$VNET" --name "$SUBNET1" --nat-gateway "$NAT_GATEWAY"
az network vnet subnet update --resource-group "$RESOURCE_GROUP" \
  --vnet-name "$VNET" --name "$SUBNET2" --nat-gateway "$NAT_GATEWAY"
```

NAT supplies internet egress. Before onboarding, separately configure the
approved routes/peering/VPN for internal Cloudera connectivity and test both
directions required by the deployment.

Create the Entra application, its service principal and secret, and the
subscription-scope Contributor assignment. The secret is captured silently and
written only to a mode-`0600` local file:

```bash
CLIENT_ID="$(az ad app create --display-name "$APP_NAME" \
  --sign-in-audience AzureADMyOrg --query appId -o tsv)"
SP_OBJECT_ID="$(az ad sp create --id "$CLIENT_ID" --query id -o tsv)"
CLIENT_SECRET="$(az ad app credential reset --id "$CLIENT_ID" \
  --display-name "$APP_SECRET_NAME" --years 1 --query password -o tsv)"

# A new service principal can take several minutes to propagate in Azure RBAC.
az role assignment create --role Contributor \
  --assignee-object-id "$SP_OBJECT_ID" \
  --assignee-principal-type ServicePrincipal \
  --scope "/subscriptions/$SUBSCRIPTION_ID"
# Optional: the repository's downstream blob-artifact workflow uses this role.
# Prefer a storage-account scope instead of subscription scope if available.
az role assignment create --role "Storage Blob Data Contributor" \
  --assignee-object-id "$SP_OBJECT_ID" \
  --assignee-principal-type ServicePrincipal \
  --scope "/subscriptions/$SUBSCRIPTION_ID"

CREDENTIAL_DIR="${HOME}/.config/cloudera-cloud-factory"
CREDENTIAL_FILE="${CREDENTIAL_DIR}/${PREFIX}-azure-credential.json"
install -d -m 700 "$CREDENTIAL_DIR"
test ! -e "$CREDENTIAL_FILE" || {
  echo "Refusing to overwrite existing credential file: $CREDENTIAL_FILE" >&2
  exit 1
}
umask 077
export TENANT_ID SUBSCRIPTION_ID CLIENT_ID CLIENT_SECRET RESOURCE_GROUP VNET CREDENTIAL_FILE
python3 - <<'PY'
import json
import os

credential = {
    "tenant_id": os.environ["TENANT_ID"],
    "subscription_id": os.environ["SUBSCRIPTION_ID"],
    "client_id": os.environ["CLIENT_ID"],
    "client_secret": os.environ["CLIENT_SECRET"],
    "resource_group": os.environ["RESOURCE_GROUP"],
    "vnet": os.environ["VNET"],
}
with open(os.environ["CREDENTIAL_FILE"], "x", encoding="utf-8") as output:
    json.dump(credential, output, indent=2)
    output.write("\n")
PY
chmod 600 "$CREDENTIAL_FILE"
unset CLIENT_SECRET
echo "Credential bundle saved with mode 0600 at $CREDENTIAL_FILE"
```

Create the NFS account, share, private DNS zone/link, and private endpoint:

```bash
az storage account create --resource-group "$RESOURCE_GROUP" \
  --name "$NFS_ACCOUNT" --location "$LOCATION" \
  --kind FileStorage --sku Premium_LRS \
  --https-only false --public-network-access Disabled
STORAGE_ID="$(az storage account show --resource-group "$RESOURCE_GROUP" \
  --name "$NFS_ACCOUNT" --query id -o tsv)"
az storage share-rm create --resource-group "$RESOURCE_GROUP" \
  --storage-account "$NFS_ACCOUNT" --name "$FILE_SHARE" \
  --quota "$FILE_SHARE_QUOTA_GIB" --enabled-protocols NFS \
  --root-squash NoRootSquash

az network private-dns zone create --resource-group "$RESOURCE_GROUP" \
  --name "$PRIVATE_DNS_ZONE"
VNET_ID="$(az network vnet show --resource-group "$RESOURCE_GROUP" \
  --name "$VNET" --query id -o tsv)"
DNS_ZONE_ID="$(az network private-dns zone show --resource-group "$RESOURCE_GROUP" \
  --name "$PRIVATE_DNS_ZONE" --query id -o tsv)"
az network private-dns link vnet create --resource-group "$RESOURCE_GROUP" \
  --name "${PREFIX}-files-link" --zone-name "$PRIVATE_DNS_ZONE" \
  --virtual-network "$VNET_ID" --registration-enabled false
az network private-endpoint create --resource-group "$RESOURCE_GROUP" \
  --name "$PRIVATE_ENDPOINT" --location "$LOCATION" \
  --vnet-name "$VNET" --subnet "$SUBNET2" \
  --private-connection-resource-id "$STORAGE_ID" \
  --group-id file --connection-name "${PREFIX}-ccf-files-connection"
az network private-endpoint dns-zone-group create \
  --resource-group "$RESOURCE_GROUP" --endpoint-name "$PRIVATE_ENDPOINT" \
  --name file --private-dns-zone "$DNS_ZONE_ID" --zone-name file
```

For private DNS already managed elsewhere, do not create a duplicate zone or
link. Use that zone in the private endpoint DNS zone group and confirm it is
linked to this VNet. If the VNet uses custom DNS servers, configure forwarding
for `privatelink.file.core.windows.net`.

Verify the created resources and credential file without printing its secret:

```bash
az role assignment list --assignee "$SP_OBJECT_ID" \
  --scope "/subscriptions/$SUBSCRIPTION_ID" \
  --query "[?roleDefinitionName=='Contributor'].{role:roleDefinitionName,scope:scope}" -o table
az storage account show --resource-group "$RESOURCE_GROUP" --name "$NFS_ACCOUNT" \
  --query '{kind:kind,sku:sku.name,region:primaryLocation,publicAccess:publicNetworkAccess,httpsOnly:enableHttpsTrafficOnly}' -o table
az storage share-rm show --resource-group "$RESOURCE_GROUP" \
  --storage-account "$NFS_ACCOUNT" --name "$FILE_SHARE" \
  --query '{protocol:shareProtocol,quotaGiB:shareQuota}' -o table
az network private-endpoint show --resource-group "$RESOURCE_GROUP" \
  --name "$PRIVATE_ENDPOINT" --query '{state:provisioningState,dns:customDnsConfigs}' -o json
stat -f '%Lp %N' "$CREDENTIAL_FILE" 2>/dev/null || stat -c '%a %n' "$CREDENTIAL_FILE"
```

The credential file contains a client secret and must be stored and transferred
securely. The secret expires; rotate it before expiry. Add the credential in
CCF, import the VNet, select a subnet, and enable File Share for the NFS share.
The portal/CLI paths create resources outside Terraform state; do not later
enable Terraform creation for the same resources without importing them or
otherwise reconciling ownership.

## Final acceptance checklist

- [ ] Dedicated subscription selected; PIM role active for the provisioner.
- [ ] Entra application and service principal exist; secret value is stored
  securely and has a rotation/expiry owner.
- [ ] The service principal has Contributor at the subscription scope.
- [ ] VNet is in the target region and has at least two subnets; CCF can select
  at least one subnet during VNet Import.
- [ ] VM subnets can reach the internet and the approved internal Cloudera
  network; NAT alone is not evidence of internal connectivity.
- [ ] Premium `FileStorage` account and NFS share are in the VNet's region.
- [ ] Private endpoint targets the `file` subresource in the VNet; private DNS
  resolves the share hostname to the private endpoint IP.
- [ ] NFSv4.1 over TCP 2049 is permitted from the workload subnets.
- [ ] CCF cloud credential can list the subscription resources, import the
  VNet/subnet, and select the NFS share.
