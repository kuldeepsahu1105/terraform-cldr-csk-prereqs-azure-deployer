# Offline Azure infrastructure cost reporting

Requires Python **3.10+**, standard library only. Run from this repository root.
The reporting CLI never authenticates, calls an account, provisions resources,
or fetches prices. No live adapter is installed. Supply authentic provider
exports yourself; file provenance is recorded, not independently authenticated.
`make cost-test` runs without Terraform, Azure login, backend or network access.
The existing `make test`, `make check` and Terraform CI workflow remain unchanged;
cost tests have their own path-filtered/manual workflow, `cost-reports.yml`.
Reporting is opt-in and cannot fail a Terraform plan/apply/destroy lifecycle.

## Safe local example

```bash
make cost-test
make cost-report \
  COST_TERRAFORM_JSON=tests/fixtures/costs/terraform-show.json \
  COST_CONFIG=tests/fixtures/costs/config.json \
  COST_PRICES=tests/fixtures/costs/retail-recorded.json
```

Outputs are `artifacts/costs/prereqs-cost-report.{txt,json,csv}`, mode `0600`,
gitignored. The VM inventory and usage are **synthetic**. The Retail fixture is
a recorded unauthenticated public Azure response, captured on 2026-10-25 UTC;
its exact query/retrieval timestamp are in `tests/fixtures/costs/config.json`.
The example subtotal is **USD 30.9504** for 744 Linux B2s hours, **not today's
quote**. OS disk cost and actuals remain unavailable. The billing test fixture
`tests/fixtures/costs/billing-synthetic.csv` is synthetic, not a customer bill.
Never use fixture prices/inventory as deployment evidence.

`tests/fixtures/costs/retail-nat-recorded.json` is a second native public response
recorded on 2026-10-25 from
`https://prices.azure.com/api/retail/prices?$filter=serviceName%20eq%20%27NAT%20Gateway%27`.
It preserves the provider's primary **Global** Commercial and US Gov records;
tests ensure only the explicitly justified Commercial meter can apply. Its
historical numbers are test data, not a current-price promise.

## Operator files and pre-run checklist

```bash
umask 077
mkdir -p artifacts/costs
cp tests/fixtures/costs/config.json artifacts/costs/config.json
vi artifacts/costs/config.json
# Put your provider exports at these exact paths:
# artifacts/costs/retail.json
# artifacts/costs/cost-details.csv          (optional)
# artifacts/costs/terraform-show.json
# artifacts/costs/resource-skus.json        (optional CPU/RAM evidence)
```

In `vi`: `i` edits; `Esc`, `:wq`, Enter saves; `Esc`, `:q!`, Enter discards.
These files are **not tfvars**, and cost settings do not alter deployment.
Do not edit the fixtures for a real run. Check all of the following:

- [ ] `schema_version = 1`, one three-letter uppercase `currency`.
- [ ] `period.start` and `period.end`: ISO dates, **end exclusive**, for the
  estimate only. Set explicit active `hours` (at most calendar hours in period);
  they apply to each VM, gateway, Bastion and IP. Split reports for differing
  active-hour scenarios. Disk/IP charges can continue while a VM is stopped.
- [ ] `inventory_as_of`: actual inventory export time with UTC offset; not plan
  approval, last apply time, or a claim of refresh. Plan = desired post-plan
  inventory; state = last recorded deployed inventory, possibly stale.
- [ ] Replace **every fixture address, selector, assumption, timestamp, URL and
  SKU**. Empty `bindings: {}` is valid and produces unavailable monetary costs.
- [ ] With `--prices`, set `price_source.source` to the exact export URL/source,
  and `retrieved_at` to its actual timezone-aware retrieval time. Remove
  `price_source` entirely if not supplying prices. No implicit cache or fallback.
- [ ] Review all output unpriced components/exclusions, not just the subtotal.
  Do not use this as a complete subscription budget or sum shared reports.

For a saved plan **already reviewed/exported by an authorized operator**, this
local conversion does not refresh providers or provision anything:

```bash
umask 077
terraform show -json reviewed.tfplan > artifacts/costs/terraform-show.json
```

For an **already downloaded** state, use
`terraform show -json downloaded.tfstate > artifacts/costs/terraform-show.json`.
Do not use `terraform show` with no filename here: it may read the configured
remote backend. Obtaining new plan/state/account exports is a separate,
authorized workflow, not part of the offline report command.

**Plan/state JSON can contain plaintext secrets**, even when Terraform marks
values sensitive. Keep exports local in this ignored directory; never attach
them to issues/PRs or upload as public CI artifacts. Reports use an attribute
allowlist (no VM passwords/custom data, storage keys or Terraform outputs).
Resource names/IDs, billing amounts and source strings are still confidential.
Do not put tokens in source URLs. Securely retain/remove exports under your
organization's policy; unlinking a file is not guaranteed secure erasure.

## Retail Prices contract

`artifacts/costs/retail.json` is the native Azure Retail Prices response:
`{"Items": [...], "NextPageLink": null}`. Follow **all** `NextPageLink`s before
use; combine their `Items` into one envelope without duplicate records and retain
the exact retrieval provenance. Do not concatenate JSON documents. All numeric
JSON values are parsed with `Decimal`; money is not binary floating point.

A binding key is `<Terraform address>::<component>`. Addresses, instance indices
and quantities come from `terraform show -json`, not feature booleans or subnet
counts. Every selector must contain the provider's exact `meterId`, `meterName`,
`productName`, `skuName`, `armSkuName` (often empty), `serviceName`,
`armRegionName`, and `unitOfMeasure`. Selection additionally requires the
configured currency, `type = Consumption`, primary meter flag, effective date
at/before estimate start, and a single flat zero-start tier. Duplicate,
ambiguous/versioned/tiered bindings or a known mid-period rate change are errors,
not arbitrary first matches. Missing eligible rates remain unavailable.
Keep all tiers/versions for a selected meter; **do not delete them to force a
flat result**. Subscription-wide tiered/free allowances cannot be inferred from
this inventory, so omit those bindings until independently modeled.

The engine checks this deployer's Canonical Ubuntu Linux/non-Windows/non-Spot SKU, service, regional/global
scope, Basic/Standard Bastion and IP SKU, Standard ZRS storage and known Premium
LRS disk size tier. It does not infer image disk size, Files usage from quota,
or blob capacity from account existence. Unsupported/unknown meter units are
errors. A global/blank meter region for a regional resource requires a nonempty
`region_reason` in that binding, recording why the provider's global meter applies.

| Terraform type | Components | Quantity basis |
|---|---|---|
| `azurerm_linux_virtual_machine` | `compute`, `os_disk` | active hours; explicit disk-month fraction |
| `azurerm_managed_disk` | `disk` | explicit disk-month fraction |
| `azurerm_nat_gateway` | `gateway`, `processed_data` | active hours; explicit GB |
| `azurerm_bastion_host` | `host`, `outbound_data` | active hours; explicit GB |
| `azurerm_public_ip` | `address` | active hours, once per IP |
| `azurerm_storage_account` | `blob_capacity`, `operations`, `egress` | explicit GB-month, operations, GB |
| `azurerm_storage_share` | `file_capacity`, `operations` | explicit GB-month, operations |
| public/private DNS zone | `zone`, `queries` | explicit zone-month fraction; queries |

For nonhourly components add `usage: {"quantity": "25000", "unit": "operations"}`
and a precise nonempty `assumption`. This is **25,000 operations**, not 25,000
blocks: with Azure `10K`, the charged quantity is `25000 / 10000`.
`1M` means a million queries; `1 GB/Month` means GB-month, **not GB times hours**;
`1/Month`/`1 Month` is resource-month. Monthly fractions must explicitly state the
provider proration convention used; there is no implicit 730-hour conversion.
`1` is accepted for operations only, **not guessed to mean a DNS month**.
GB and GiB are not silently interchangeable. An explicit quantity of `"0"` is a
usage assumption, never the default for missing input.

The current flat model intentionally leaves tiered DNS-zone (`unitOfMeasure=1`)
and nonprimary regional networking rates unpriced. Unknown region, VM size or
disk tier must be resolved from a new authentic inventory, not guessed. Storage
account operations represent only the selected transaction meter; Files has
separate capacity/operations, and other operations/tiers stay excluded.
Separate storage resources cannot both own the same billed usage; partition
operator usage explicitly. An account-wide transaction count must not be reused
as the Files transaction count.

Azure Retail prices are undiscounted Commercial Cloud reference rates, not
negotiated agreement or invoice prices. USD is Microsoft's retail pricing
currency; non-USD responses are reference estimates. `effectiveStartDate` is not
a retrieval timestamp or validity guarantee; snapshots have no known expiry.
The report records both dates and SHA-256, warns that rates are offline and
constant over the selected period, and makes **no live/current-price claim**.
Reservations, savings-plan entries, Dev/Test and Spot prices are not substituted.
No FX conversion, tax, discount or estimate-plus-actual summation occurs.

## Actual billed / Cost Management data

To add actuals, put **one nonoverlapping, reconciled Cost Details CSV** at
`artifacts/costs/cost-details.csv` and add this object to
`artifacts/costs/config.json` with `vi`:

```json
"actuals": {
  "source": "Your exact Azure Cost Management ActualCost export identifier",
  "exported_at": "2026-10-02T12:00:00Z",
  "data_through": "2026-10-01T00:00:00Z",
  "period": {"start": "2026-09-01", "end": "2026-10-01"},
  "metric": "ActualCost",
  "subscription_id": "your-real-subscription-id",
  "tags": {"Prefix": "your-real-prefix"},
  "complete": false,
  "finalized": false
}
```

The dates above illustrate a September usage/charge-date window, **not** a claim
about your billing cycle or invoice period. Actual and estimate periods may
differ and remain separate. `data_through` is the provider/export data watermark,
not merely download time. Times must satisfy watermark <= export <= generation.
An open period or partial export must remain `finalized=false`/`complete=false`.
These flags are **operator attestations**, not verified by a local file.

Supported columns (case-sensitive provider field names):
`Date,SubscriptionId,ResourceId,CostInBillingCurrency,BillingCurrencyCode,ChargeType,Tags`.
Additional native columns are accepted and participate in duplicate detection.
`InvoiceId` is retained when supplied. Dates can be ISO `YYYY-MM-DD` or Azure
US `M/D/YYYY`; tags must be a JSON object (empty string means no tags). For
another provider CSV schema, normalize column names/date/tag serialization
locally and preserve original export plus transformation provenance in `source`;
do not rename `AmortizedCost`, pricing-currency cost, quantity or effective rate
to `CostInBillingCurrency`.

All rows must be within the declared exclusive-end period and use the report
currency. Invalid amounts, schema/columns, periods, currencies, duplicate rows
and unknown charge types fail explicitly. Reconcile duplicate/overlapping source
files **before** reporting; the CLI will not deduplicate charges or combine
multiple exports. Byte-identical legitimate charges also require source-side
reconciliation rather than silently being dropped.

Only rows matching the explicit subscription, **managed inventory ARM IDs**
(case-insensitive), and **all requested exact tag key/value pairs** are included.
`tags: {}` means no tag filter, not subscription-wide cost attribution. Scope
IDs and excluded-row count are recorded; blank/unallocated IDs, unrelated
resources, missing/nonmatching tags and other subscriptions are excluded.
Use state inventory with stable IDs for billing; an all-unknown plan cannot
establish a resource billing scope. No row for a resource is **not evidence of
zero spend**. Shared resources are included once in full, not apportioned.

`Usage`, `Purchase`, `Refund`, `Credit` records preserve their signed exported
amount. Provider `CostInBillingCurrency` is **before prepaid credits and taxes**:
negative refunds/credit rows are preserved, but prepaid-credit balances are not
invented or subtracted. Amortized metrics are rejected. Cost Management data for
an open period is provisional; it is not necessarily the invoice amount.
Final scoped `total` requires nonempty matching records, both attestations true
and a watermark reaching the exclusive period end. Otherwise only the observed
`subtotal` is available (null if no matching records). Even a finalized scoped
total is not an entire subscription bill, prepaid-credit-adjusted or tax total.

## Physical infrastructure and node breakdown

Every report has `resources[].specifications`,
`estimates.resource_breakdown`, `estimates.type_rollups`, and separately
`actuals.type_rollups`. CSV has dedicated `resource_breakdown`, `type_rollup`
and `actual_type_rollup` categories with count/spec/rate columns; TXT displays
them in an additional inventory/type-rollup table. These are **views of the
same charges, not extra charges**. Do not sum them together with ledger rows.

The breakdown separates Terraform `resource_count`, physical object count,
VM `node_count`, meter usage quantity and billing record count. Association
resources can share their subnet/gateway's ARM ID; they have no separate billing
identity and physical count zero. Actual managed objects with duplicate ARM IDs
are rejected rather than charged twice. Shared gateways/IPs are counted once,
not once per subnet/attachment. Unknown future resource types retain their
resource count but unknown physical count, specs and costs.

Node role is the evidenced `NodeRole` Terraform tag or `admin` for this
repository's known admin VM address; otherwise null. Node type comes from VM
`size`. CPU/RAM are **never guessed from a size name**. Optionally supply an
authentic already-exported Azure Compute Resource SKUs inventory:

```bash
vi artifacts/costs/config.json
# Add sku_source with actual provenance/time:
# "sku_source": {
#   "source": "Your exact Azure Compute Resource SKUs export identifier",
#   "retrieved_at": "2026-10-25T12:00:00Z"
# }
# Place your saved export at artifacts/costs/resource-skus.json.
make cost-report \
  COST_PRICES=artifacts/costs/retail.json \
  COST_SKUS=artifacts/costs/resource-skus.json
```

The CLI flag is `--sku-inventory artifacts/costs/resource-skus.json`. This
optional export can be the native `az vm list-skus` array or REST
`{"value":[...],"nextLink":null}` envelope. Follow all REST pages first.
The reporter does not execute `az`, authenticate, or query the subscription.
It joins exact `resourceType=virtualMachines`, SKU `name`, and `locations`;
capability `vCPUsAvailable` (or `vCPUs` if absent) and `MemoryGB` are read as
provider values. Memory is labeled `memory_gb`, preserving that provider field
without claiming a GB/GiB conversion. Duplicate capabilities/SKU locations or
unfollowed pages fail explicitly. Unmatched capabilities remain null.

Disk entries retain observed type, size, provisioned IOPS, throughput in **MB/s**
(`disk_mbps_read_write`), performance tier and count; unavailable fields stay
null. No performance specifications are inferred from capacity or price.
Managed-disk performance tier overrides are respected when present. VM OS-disk
estimates use the known provisioned-size tier and assume default performance;
nondefault performance/burst/mount charges remain excluded. An unknown image
disk size remains unpriced. This deployer creates no load balancer or downstream
CSK worker nodes, so it does not invent such inventory or rates.

Each node shows active hours, compute hourly rate and compute period cost.
Type rollups group resource type, role, VM type and region, showing per-node
rate/period cost only when common and known across members, plus summed group
compute and priced subtotal. A full calendar-month report is monthly; an
arbitrary input period is **not relabeled as monthly**. Resource and type
priced-subtotal sums reconcile exactly to the estimate priced subtotal; actual
rollups reconcile separately to the scoped billed subtotal. Missing component
costs never become zero totals. Intrinsic child resources absent from Terraform
inventory (such as a VM's separately billed managed OS-disk ARM ID) are not
invented for billing scope; charges on those IDs remain excluded.

## Generate and inspect all formats

```bash
make cost-report \
  COST_PRICES=artifacts/costs/retail.json \
  COST_BILLING=artifacts/costs/cost-details.csv
# Omit COST_BILLING and config.actuals when no billing data is available.
# Omit COST_PRICES and config.price_source when no price data is available.
vi artifacts/costs/prereqs-cost-report.txt
vi artifacts/costs/prereqs-cost-report.json
vi artifacts/costs/prereqs-cost-report.csv
```

Equivalent direct CLI:

```bash
python3 scripts/cost_report.py \
  --terraform-json artifacts/costs/terraform-show.json \
  --config artifacts/costs/config.json \
  --prices artifacts/costs/retail.json \
  --billing-csv artifacts/costs/cost-details.csv \
  --output-prefix artifacts/costs/prereqs-cost-report
```

Invalid input exits **2** with a `cost-report:` diagnostic, before writing reports.
I/O failures are reported explicitly; a failed write can leave partial outputs,
so use output files only after a successful exit. Generation overwrites the same
three outputs at mode `0600`; symlinks and input/output collisions are rejected.

JSON **schema_version=1** has stable top-level `metadata`, `resources`,
`estimates`, `actuals`, `coverage`, `warnings`. Money/quantities are unrounded
decimal strings; null means unavailable. Resource identities include provider,
subscription (null for unknown plan IDs), region, resource ID, Terraform address
and provenance. Consumers must not add totals across shared inventories.
Inputs support up to 28 significant digits and decimal exponent magnitude 12.
Arithmetic uses precision 128 with an inexact-operation trap: costs are not
silently rounded, including when very large and very small charges coexist.

`estimates.priced_subtotal` is only priced components, null when none are priced.
`estimates.total` is deliberately always null because excluded usage and services
prevent a complete infrastructure quote. Status is `incomplete` or `unavailable`.
Coverage lists each unpriced component, managed resources without a direct
modeled meter (not a guarantee of zero associated charges), and exclusions.
TXT and CSV expose the same ledger, summaries, and **every** canonical JSON
field as JSON-pointer/value metadata rows; missing ledger amounts are blank.
Do not sum metadata, subtotal and detail rows together.

The legacy Terraform `write_cost_report=true` still writes the feature checklist
`<artifact_directory>/<prefix>-cost-assumptions.txt` and `cost_report_file` still
points there. Priced artifacts are a separate explicit post-plan/post-apply
offline step: no subprocess, Python dependency or network access was added to
Terraform resource lifecycle.

## Verified provider references

Semantics reviewed 2026-10-25 against Microsoft documentation and public Retail
responses, without account/credential access:

- [Retail API fields, primary meters, pagination, currency and price types](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices)
- [Cost Details fields, CostInBillingCurrency, ChargeType and dates](https://learn.microsoft.com/en-us/azure/cost-management-billing/automate/understand-usage-details-fields)
- [Cost Management freshness, invoice finalization and excluded credits/taxes](https://learn.microsoft.com/en-us/azure/cost-management-billing/costs/understand-cost-mgt-data)
- [Premium SSD provisioned-size tiers](https://learn.microsoft.com/en-us/azure/virtual-machines/disks-types)
- [Native Azure Compute Resource SKUs capabilities](https://learn.microsoft.com/en-us/rest/api/compute/resource-skus/list)

Tests use the recorded Linux/Windows Retail response and explicitly synthetic
inventory, transaction-unit and billing fixtures. No genuine account billing
export or deployment was accessed/validated during implementation.
