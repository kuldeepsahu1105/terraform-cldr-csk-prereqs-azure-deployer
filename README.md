# Azure CSK, CCF & AWC prerequisites

Azure infrastructure for Cloudera CSK, self-managed CCF and AWC.
[Full reference](docs/README-full-reference.md) ·
[Migration and operations](docs/README-operational-reference.md) ·
[CCF prerequisites](docs/ccf-azure-prerequisites-runbook.md)

## ⚠️ Before you run

- Terraform 1.9+, Azure CLI, an active subscription, resource/role-assignment
  access and Entra application permissions are required. Contributor alone
  cannot assign roles.
- Defaults create billable resources, a public admin VM, DNS zones, Route 53
  delegation and a subscription-scoped workload identity. Review trusted
  `admin_source_cidrs`, DNS ownership, permissions and costs.
- Existing deployment? Back up state/data and review
  [migration warnings](docs/README-operational-reference.md#prefix-driven-naming);
  do not apply unexpected replacements or deletions. Shared parent DNS across
  clouds requires distinct prefixes or coordinated delegation ownership.
- State, saved plans, generated SSH keys and the default credential bundle can
  contain secrets. Use an encrypted, access-controlled host and backend; never
  commit them.

## Quick start

🔑 Terraform's default `azure_cli` mode uses this CLI session, not a deployment
app secret:

```bash
az login
az account list --query '[].{Name:name,SubscriptionId:id,TenantId:tenantId,State:state}' -o table
az account set --subscription "<subscription-id-or-name>"
az account show --query '{subscriptionId:id,tenantId:tenantId,account:user.name}' -o json
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
```

Default Route 53 delegation also needs separate AWS credentials; see
[DNS configuration](docs/README-operational-reference.md#prefix-driven-naming).

## 🚀 Deploy

Run from the repository root. `awcdev` is an example **deployment prefix** for
resource/artifact names, not a credential, subscription or workspace. Choose
and retain your own. Select the existing workspace; create it with
`terraform workspace new awcdev` only for a new deployment.

```bash
terraform init                    # Initializes the configured backend.
terraform workspace select awcdev
terraform workspace show
```

There is no equivalent Make target for deployment initialization or workspace
selection: `make init` uses `-backend=false` for local checks.

Choose **one** input/command path:

### Make + YAML

Copy the [YAML sample](terraform-inputs.yaml.sample), set your prefix, owned
domain, parent zone, trusted CIDRs and SSH public key; review all defaults.
Keep secrets in protected environment variables, not YAML.

```bash
test ! -e terraform-inputs.awcdev.yaml && cp terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
vi terraform-inputs.awcdev.yaml
make validate
make plan PREFIX=awcdev YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=awcdev.tfplan
terraform show awcdev.tfplan
# After reviewing and approving the entire plan:
make apply PREFIX=awcdev PLAN_FILE=awcdev.tfplan
```

YAML `prefix`, `PREFIX` and the selected workspace must match; use a new plan
filename. The Make workflow rejects auto-loaded tfvars and `TF_CLI_ARGS*`;
audit `TF_VAR_*`. `make plan` creates a new plan; `make apply` applies the
previously reviewed saved plan without replanning or rereading YAML. It checks
the plan's prefix and current workspace, and blocks destruction, replacement
or unsafe attachment changes for protected admin entry points, including drift.
It does **not** block all destructive changes.
[Guard details](docs/README-operational-reference.md#yaml-input-and-reviewed-saved-plan).

### Direct Terraform + tfvars

Copy the [tfvars sample](terraform.tfvars.sample), then review the same settings
and DNS credentials. The file is not automatically loaded.

```bash
test ! -e terraform.tfvars.dev && cp terraform.tfvars.sample terraform.tfvars.dev
vi terraform.tfvars.dev
terraform validate
umask 077
test ! -e awcdev.tfplan && test ! -L awcdev.tfplan && terraform plan -var-file=terraform.tfvars.dev -out=awcdev.tfplan
terraform show awcdev.tfplan
# After reviewing and approving the entire plan:
terraform apply awcdev.tfplan
```

Use a new saved-plan filename and review it privately. Direct Terraform does **not** run
the Make YAML or admin-entry-point checks; Terraform cannot consume YAML
directly as a variable file. Both paths require reviewing the complete plan, including
subscription, workspace, role scopes, costs and deletions.

## 🧰 Checks & outputs

| Step | Make | Direct Terraform |
|---|---|---|
| Format check | `make fmt-check` | `terraform fmt -check -recursive` |
| Backend-free init | `make init` | `terraform init -backend=false` |
| Validate | `make validate` | `terraform validate` |
| Full repository checks | `make check` | No single Terraform equivalent; includes `terraform test` and other checks |
| Outputs | No Make target | `terraform output` |

Use backend-free init only for isolated checks; reinitialize the intended
backend before deployment. After apply, protect the plaintext
`<prefix>-azure-credentials.json` and generated SSH key; securely transfer and
remove the bundle, then rotate/revoke as appropriate. See
[credential handoff](docs/README-full-reference.md#local-credential-handoff).

## 📚 More

[Configuration checklist](docs/README-full-reference.md#configuration-and-pre-run-checklists) ·
[DNS toolkit](scripts/ccf-dns/README.md) ·
[Cost report](docs/cost-report.md) ·
[Grafana](dashboards/grafana/README.md)

Hosted CCF registration is disabled by default; enabling it provides a manual
handoff, not an API call. Verify current
[Cloudera requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-azure-azure-requirements.html).

<!-- BEGIN_TF_DOCS -->
<!-- END_TF_DOCS -->
