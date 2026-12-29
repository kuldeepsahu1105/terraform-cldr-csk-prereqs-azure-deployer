# Changelog

Notable changes are grouped by date; this repository has no tagged releases yet.

## Unreleased

### Added

- `make help` and `make man [TOPIC=...]`, a man-style operator manual
  (`docs/MANUAL.md`).

### Changed

- Admin VM bootstrap retries Ansible Galaxy and, if it stays unavailable,
  installs the collections from the PyPI `ansible` package.
- Admin VM bootstrap installs kubectl from the current stable Kubernetes apt
  repository; the retired `v1.30` repository's signing key has expired.
- New deployments default to `<prefix>-awc-prereqs-rg` for the resource
  group. Existing deployments using the former `<prefix>-awc-rg` default
  should explicitly set `resource_group_name` to their existing name before
  planning, without changing `create_resource_group`. Otherwise the group and
  dependent resources may be replaced with potential data loss; back up state
  and data and review the entire plan before any migration.
- Application public and private DNS zones remain enabled by default, but their
  derived name is now `<prefix>.<base_dns_domain>`. Existing deployments can
  preserve their previous names with explicit zone-name overrides; otherwise
  review the destructive replacement and DNS migration before applying.
- Parent NS delegation is now enabled by default using Route 53 and requires
  explicit AWS credentials and parent zone name. Azure parent delegation
  remains available. Set `create_parent_dns_delegation = false` to preserve the
  previously disabled behavior; existing Azure-parent users must explicitly set
  `parent_dns_provider = "azure"` to retain it.
- Default resource group and network resource names use `<prefix>-awc-*`.
  The sample private subnet keys are now `private-1` and `private-2`. Existing
  deployments can see resource replacement and changed subnet state addresses;
  review plans and back up state and data before applying.

## 2026-12-03

### Changed

- The default profile now includes a public-facing subnet, NAT Gateway, public
  admin VM with bootstrap and DNS tooling, blob storage, Premium NFS share, and
  public/private DNS zones. Review the Cloudera VPN source CIDRs and supply
  owned DNS names before planning. The admin SSH key is generated in a
  prefix-named mode-0600 PEM file unless an existing public key is provided.
  These resources incur charges; review
  exposure, associations and the plan for existing deployments. Explicit
  tfvars continue to override the defaults.

## 2026-12-01

### Added

- Optional Premium Azure Files NFS share with a private endpoint and private DNS
  for Cloudera Cloud Factory shared storage.
- Azure prerequisites runbook covering Terraform, Azure portal, and Azure CLI
  provisioning.
- Azure DNS role assignments, Route 53 record synchronization, and AWS CLI v2
  installation for the admin VM.

### Changed

- The default workload identity role changed from subscription-scoped `Owner`
  to `Contributor`, alongside `Storage Blob Data Contributor`. Existing
  deployments should review the resulting role-assignment changes before apply.
- At least two private and/or public subnet entries are required.

## 2026-11-13

### Added

- Opt-in admin VM bootstrap and Azure DNS/Caddy toolkit.
- Offline Azure cost reports and expanded cost estimate coverage.
- File-share resource group output and CI coverage for cost reports.

### Changed

- Hardened Azure DNS synchronization preflight and used the configured admin
  account during bootstrap.

## 2026-10-28

- Added portable Grafana dashboard validation.

## 2026-10-27

- Added Azure block blob data-plane permissions for the workload identity.

## 2026-10-20 to 2026-10-25

- Created the Azure CSK, CCF, and AWC prerequisites Terraform deployer.
- Added default workload identity creation and credential handoff, Azure CLI
  authentication, Entra application ownership, and propagation handling.
- Added configuration and secret-export guidance and rejected placeholder
  Azure account IDs.
