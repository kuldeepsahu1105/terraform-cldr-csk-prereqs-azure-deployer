# Azure CSK, CCF & AWC prerequisites

Terraform for Azure networking, administration, storage, DNS and identity before
deploying Cloudera CSK, self-managed CCF and AWC.

📘 [Full reference](docs/README-full-reference.md) ·
📚 [Operational details and migration guidance](docs/README-operational-reference.md) ·
🧭 [CCF Azure prerequisites](docs/ccf-azure-prerequisites-runbook.md)

## ⚠️ Before you start

- **Existing deployment?** Back up state and data, preserve existing names and
  subnet keys, and review the [resource and DNS migration warnings](docs/README-operational-reference.md#prefix-driven-naming).
  Never apply an unexpected replacement or destroy.
- **Review exposure and cost.** Defaults include a public admin VM, public IPs,
  NAT Gateway, Premium NFS, storage and DNS. Review the sample's Cloudera VPN
  `admin_source_cidrs`; supply your own trusted ranges.
- **Protect secrets.** Defaults create a subscription-scoped workload identity
  and a plaintext credential bundle; generated SSH keys, Terraform state and
  plans also contain sensitive material. Use an encrypted, access-controlled
  host and state backend; never commit secrets.
- **DNS ownership matters.** Public/private zones and Route 53 parent delegation
  are on by default. Supply an owned domain, parent zone and AWS credentials,
  choose an [Azure parent](docs/README-operational-reference.md#prefix-driven-naming),
  or explicitly disable delegation. With a shared parent domain across clouds,
  use distinct prefixes or coordinate DNS ownership; never independently manage
  the same delegation in multiple states.

## ✅ Prerequisites

- Terraform **1.9+**, Azure CLI and an active Azure subscription.
- Azure resource and role-assignment permissions plus Entra permissions to
  create the default application, service principal and secret. `Contributor`
  alone cannot assign roles.
- An approved network, DNS and access plan. Check the
  [configuration checklist](docs/README-full-reference.md#configuration-and-pre-run-checklists)
  and current [Cloudera Azure requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-azure-azure-requirements.html).

## Quick start

Run from the repository root. The default `azure_cli` mode uses the signed-in
Azure CLI identity for Terraform; it does not require a deployment app secret.
`awcdev` is an illustrative deployment prefix used to name resources and
artifacts, not a credential, subscription or workspace. Choose your own stable
prefix and retain it for the deployment. The `dev` workspace below is separate
and does not automatically select a configuration file.

```bash
az login
az account list --query '[].{Name:name,SubscriptionId:id,TenantId:tenantId,State:state}' -o table
az account set --subscription "<subscription-id-or-name>"
az account show --query '{subscriptionId:id,tenantId:tenantId,account:user.name}' -o json
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"

test ! -e terraform.tfvars.dev && cp terraform.tfvars.sample terraform.tfvars.dev
vi terraform.tfvars.dev
# Choose a stable prefix and set DNS/delegation inputs; review CIDRs and defaults.

terraform init
terraform validate
terraform workspace select dev
terraform workspace show
terraform plan -var-file=terraform.tfvars.dev
```

For a **new** deployment only, create its workspace with
`terraform workspace new dev` instead of selecting it. Never create a new
workspace merely because selecting an existing one failed.

Confirm the subscription, backend, workspace, role scopes, costs and **entire**
plan before applying. `terraform.tfvars.dev` is not automatically loaded:

```bash
terraform apply -var-file=terraform.tfvars.dev
```

Review the confirmation plan again. For production state and automation, see
[remote state](docs/README-full-reference.md#optional-remote-state-configuration)
and [identity and access](docs/README-full-reference.md#identity-and-access).
### Alternative: YAML + Make

After Azure login and subscription selection above, prepare the
[sample YAML](terraform-inputs.yaml.sample). Replace all placeholders: review
the example `prefix: awcdev`, set an owned DNS domain, parent zone, trusted
admin CIDRs and a valid SSH public key; review defaults and delegation. Supply
Route 53 credentials via protected `TF_VAR_route53_*` environment variables
when delegation is enabled, not in YAML.

```bash
test ! -e terraform-inputs.awcdev.yaml && cp terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
vi terraform-inputs.awcdev.yaml
terraform init
terraform workspace select awcdev
make plan PREFIX=awcdev YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=awcdev.tfplan
terraform show awcdev.tfplan
# Only after reviewing and approving the entire saved plan:
make apply PREFIX=awcdev PLAN_FILE=awcdev.tfplan
```

For a new deployment only, use `terraform workspace new awcdev` instead of
`select`. This Make workflow requires the workspace name to match the chosen
YAML `prefix` and `PREFIX`, even though they are separate concepts; use a
new `.tfplan` path. Apply uses the saved plan, not the YAML. Planning rejects
auto-loaded tfvars and `TF_CLI_ARGS*` overrides; audit `TF_VAR_*` values.
Plans and YAML may contain secrets. The apply guard protects specific admin
entry-point resources, not every change; see the
[YAML workflow and safeguards](docs/README-operational-reference.md#yaml-input-and-reviewed-saved-plan).

## 📦 After apply

```bash
terraform output
terraform output -raw csk_prereqs_json_file
terraform output -raw cost_report_file
```

The prerequisites JSON and cost assumptions are non-secret. The default
`<prefix>-azure-credentials.json` is **plaintext secret material**, even with
mode `0600`: transfer securely, remove the local copy after handoff and
rotate/revoke as appropriate. A generated SSH private key is also stored
locally and in state. See [credential handoff](docs/README-full-reference.md#local-credential-handoff).

## 🧰 Operations

For repository-only checks in an isolated checkout (no Azure deployment):

```bash
make fmt-check
make init       # Initializes with -backend=false.
make validate
make check
```

Reinitialize the intended backend before deployment; `make check` runs mocked
tests and repository checks, not a live Azure plan.

| Need | Guide |
|---|---|
| Network, identity, DNS and existing-resource settings | [Full reference](docs/README-full-reference.md) |
| Migration, NSG ownership and deliberate teardown | [Operational reference](docs/README-operational-reference.md#deployment-models) |
| CCF filesystem and network setup | [CCF prerequisites runbook](docs/ccf-azure-prerequisites-runbook.md) |
| DNS records and Caddy | [DNS toolkit](scripts/ccf-dns/README.md) |
| Independent Route 53 delegation | [Route 53 root](route53-delegation/README.md) — never manage the same record in two states |
| Cost estimates and dashboards | [Cost reporting](docs/cost-report.md) · [Grafana](dashboards/grafana/README.md) |

Hosted CCF registration is disabled by default; enabling it provides a manual
handoff, not an API call. This deployer does not satisfy every Cloudera
requirement; verify current product and cloud support before deployment.

<!-- BEGIN_TF_DOCS -->
<!-- END_TF_DOCS -->
