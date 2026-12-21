# Azure prerequisites for CSK, CCF & AWC

Deploy Azure networking, DNS, storage and identity before installing Cloudera Anywhere Cloud.

**Author & maintainer: Kuldeep Sahu**

📘 [Full reference](docs/README-full-reference.md) ·
🛠️ [Operations & migration](docs/README-operational-reference.md) ·
🧭 [CCF runbook](docs/ccf-azure-prerequisites-runbook.md)

## 🧭 Before you begin

| Check | Action |
|---|---|
| **Access** | Install Terraform 1.9+ and Azure CLI. The deployer needs Azure resource and role-assignment access plus Entra application permissions; Contributor alone cannot assign roles. |
| **Exposure & cost** | Defaults create billable resources, a public admin VM, DNS zones, Route 53 delegation and a subscription-scoped workload identity. Review `admin_source_cidrs`, DNS ownership and costs. |
| **Existing deployments** | Back up state/data and review [migration warnings](docs/README-operational-reference.md#prefix-driven-naming). Do not apply unexpected replacements or deletions. |
| **Secrets** | Protect state, plans, generated SSH keys and the plaintext credential bundle on an encrypted, access-controlled host and backend. Never commit them. |

> [!IMPORTANT]
> With a shared parent DNS domain across clouds, use distinct prefixes or
> coordinate delegation ownership. The default Route 53 delegation needs separate
> AWS credentials; see [DNS configuration](docs/README-operational-reference.md#prefix-driven-naming).

## Quick start

Run all commands from the repository root.

### 🔐 1 · Sign in to Azure

The default `azure_cli` mode uses this CLI session for Terraform; no deployment
app secret is needed.

```bash
az login
az account list --query '[].{Name:name,SubscriptionId:id,TenantId:tenantId,State:state}' -o table
az account set --subscription "<subscription-id-or-name>"
az account show --query '{subscriptionId:id,tenantId:tenantId,account:user.name}' -o json
export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
```

### 🗂️ 2 · Initialize and select state

`awcdev` is an example **deployment prefix** used for resource and artifact
names—not a credential, subscription or workspace. Choose and retain your own.
The workspace is separate; this example names it `awcdev` for the Make workflow.

```bash
terraform init
terraform workspace select awcdev
terraform workspace show
```

For a **new deployment only**, use `terraform workspace new awcdev` instead of
`select`. There is no Make equivalent for deployment initialization or workspace
selection: `make init` disables the backend for local checks.

### 🚀 3 · Choose a deployment path

#### 📝 Option A — Make + YAML

Copy the [YAML sample](terraform-inputs.yaml.sample); set your prefix, owned
domain, parent zone, trusted CIDRs and SSH public key. Review defaults and keep
secrets in protected environment variables, not YAML.

```bash
test ! -e terraform-inputs.awcdev.yaml && cp terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
vi terraform-inputs.awcdev.yaml
make validate
make plan PREFIX=awcdev YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=awcdev.tfplan
terraform show awcdev.tfplan
# Apply only after reviewing and approving the entire saved plan:
make apply PREFIX=awcdev PLAN_FILE=awcdev.tfplan
```

YAML `prefix`, `PREFIX` and the selected workspace must match. Use a new plan
filename. `make plan` rejects auto-loaded tfvars and `TF_CLI_ARGS*`; audit
`TF_VAR_*`. `make apply` checks the saved plan's prefix and current workspace,
then applies that plan without replanning or rereading YAML.

> [!IMPORTANT]
> Its guard blocks destruction, replacement and unsafe attachment changes for
> protected admin entry points, including drift; it does **not** block every
> destructive change. See [guard details](docs/README-operational-reference.md#yaml-input-and-reviewed-saved-plan).

#### ⚙️ Option B — Direct Terraform + tfvars

Copy the [tfvars sample](terraform.tfvars.sample) and review the same settings.
Terraform does not load `terraform.tfvars.dev` automatically or accept YAML
directly as a variable file.

```bash
test ! -e terraform.tfvars.dev && cp terraform.tfvars.sample terraform.tfvars.dev
vi terraform.tfvars.dev
terraform validate
umask 077
test ! -e awcdev.tfplan && test ! -L awcdev.tfplan && terraform plan -var-file=terraform.tfvars.dev -out=awcdev.tfplan
terraform show awcdev.tfplan
# Apply only after reviewing and approving the entire saved plan:
terraform apply awcdev.tfplan
```

> [!WARNING]
> Direct Terraform does **not** run the Make YAML or admin-entry-point checks.
> For either path, review the plan privately, including subscription, workspace,
> role scopes, costs and deletions.

### 🔒 4 · Check outputs and protect credentials

```bash
terraform output
```

There is no Make output target. Transfer the default
`<prefix>-azure-credentials.json` securely, remove the local copy, and
rotate/revoke as appropriate. Protect the generated SSH key and state too.
[Credential handoff](docs/README-full-reference.md#local-credential-handoff)

## 🧰 Checks

| Task | Make | Direct Terraform |
|---|---|---|
| Format check | `make fmt-check` | `terraform fmt -check -recursive` |
| Backend-free init | `make init` | `terraform init -backend=false` |
| Validate | `make validate` | `terraform validate` |
| Repository checks | `make check` | No single equivalent; includes `terraform test` and other checks |

Use backend-free init only for isolated checks; reinitialize the intended
backend before deployment.

## 📚 Cloudera references

- [Anywhere Cloud infrastructure overview](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-setting-up-infrastructure-overview.html)
- [Azure infrastructure requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-azure-azure-requirements.html)
- [Prepare CCF for Anywhere Cloud](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-preparing-ccf-for-awc.html)
- [CCF non-air-gapped prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-prerequisites-for-installing-cloudera-cloud-factory.html)
- [CSK cluster requirements for air-gapped CCF](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-ag-cloudera-service-for-kubernetes-cluster-for-cloudera-cloud-factory.html)

This deployer does not satisfy every Cloudera requirement. Hosted CCF
registration is disabled by default; enabling it provides a manual handoff, not
an API call.

## 📖 More guides

[Configuration checklist](docs/README-full-reference.md#configuration-and-pre-run-checklists) ·
[DNS toolkit](scripts/ccf-dns/README.md) ·
[Cost report](docs/cost-report.md) ·
[Grafana](dashboards/grafana/README.md)

<!-- BEGIN_TF_DOCS -->
<!-- END_TF_DOCS -->
