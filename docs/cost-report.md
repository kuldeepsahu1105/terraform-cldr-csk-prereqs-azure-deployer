# Offline Azure cost reports

The separate `make cost-report` workflow consumes **saved local evidence**. It
does not call Azure, Terraform, or create resources. Python 3.9+ is sufficient.
It is based on the AWS deployer's offline v1 reporting workflow, adapted to
Azure Retail Prices and Cost Management. The existing Terraform assumptions
artifact and outputs remain unchanged.

The estimator can price selected dimensions of the repository's Ubuntu VM,
Premium LRS disks, Standard NAT and IPv4 public IP, Basic Bastion, ZRS blob and
Files storage, and DNS zones and queries. Unsupported or insufficiently
evidenced dimensions remain unknown. The priced subtotal is always incomplete
and `complete_total` is null; the subtotal is null when no lines are priced.
It is not a quote. Actuals are an independent resource-group-wide observed
PreTaxCost subtotal, not an inventory total or finalized invoice; data may be
delayed or revised. No comparison or combination of actuals and estimates is
performed.

## Prepare inputs

Create a private working directory, and use only exports you trust:

```bash
mkdir -p cost-inputs
chmod 700 cost-inputs
terraform show -json saved.tfplan > cost-inputs/inventory.json
chmod 600 cost-inputs/inventory.json
```

Alternatively use `terraform show -json` against an existing state. Do not run
plan, refresh or apply merely to generate the report. Terraform JSON can expose
secrets; never commit or share the inputs. The report extracts only resource
address, type, ID, location and VM size, not arbitrary Terraform values. Provider
account/region aliases are not verified; `region` is an operator declaration.

Create `cost-inputs/config.json`, selecting the actual VM size and binding a
specific **Linux, non-Spot, non-reserved**, hourly meter returned by
Azure. This example uses placeholders, not actual prices:

```json
{
  "schema_version": 1,
  "region": "eastus",
  "currency": "USD",
  "period": {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"},
  "vm_price_bindings": {
    "Standard_D2s_v3": {"meterId": "REPLACE_WITH_METER_ID", "skuId": "REPLACE_WITH_SKU_ID"}
  },
  "price_bindings": {},
  "monthly_hours": "730",
  "usage": {}
}
```

The estimate interval has an inclusive start and exclusive end. Decimal rate
and amount strings preserve precision, while displayed amounts round each line
to cents. `monthly_hours` is an explicit modeling assumption for disk and
storage monthly meters, not invoice proration; omit it and those lines remain
unknown. Use `{}` for either binding map when prices are unavailable.

### Supported dimensions and evidence

Each `price_bindings` key below maps to the same `{ "meterId": "...",
"skuId": "..." }` object as a VM binding. Bindings are matched against exact
Retail Prices service, product, SKU, meter, unit, region, currency, consumption
type and effective date. They are never inferred from names alone. Only these
specific resource configurations are supported:

| Binding | Resource and quantity |
|---|---|
| `nat_hours`, `nat_data` | Standard NAT Gateway, continuous gateway hours and operator-declared processed GB respectively; Azure's meter is global. |
| `public_ip_hours` | Standard static IPv4 public IP, continuous hours; includes each managed NAT, Bastion and VM IP only once. |
| `bastion_hours` | Basic Bastion gateway, continuous hours; outbound data transfer is excluded. |
| `premium_disk:P6` (and other P tiers) | Premium LRS disk capacity; Terraform must expose the disk size and the operator must confirm its P tier and default performance. 1/Month is prorated with `monthly_hours`. Extra performance, bursting, snapshots and shared-disk charges are excluded. Both VM OS disks and standalone managed disks are considered; duplicate known IDs are rejected. |
| `blob_capacity` | Standard StorageV2, ZRS, Hot, non-HNS account; account-wide average hot blob GB converted with `monthly_hours`. |
| `file_capacity` | TransactionOptimized share with a known matching Standard StorageV2 ZRS account; average stored share GB converted with `monthly_hours`. Share quota is **not** usage. Unknown account IDs, tier or redundancy prevent pricing. |
| `public_dns_zone`, `private_dns_zone` | Global zone meter for one entire UTC calendar month only, with declared subscription tier-scope zone count. Partial months remain unknown. |
| `public_dns_queries`, `private_dns_queries` | Global DNS query meter; explicit queries per zone divided by one million. |

Use the exact Terraform resource address as the key in `usage`. The following
illustrates independent assumptions; replace addresses and values with verified
ones from your inventory and usage evidence. Tier-scope quantities include
**all** usage in the provider's tiering scope, including resources outside this
inventory, not just this deployment.

```json
{
  "module.network.azurerm_nat_gateway.this[0]": {"nat_data_gb": "15"},
  "module.admin.azurerm_linux_virtual_machine.admin[0]": {
    "disk_tier": "P6", "disk_default_performance": true
  },
  "module.storage.azurerm_storage_account.this[0]": {
    "blob_average_gb": "100",
    "tier_scope_usage": {"blob_capacity": "200"}
  },
  "module.storage.azurerm_storage_share.this[0]": {"file_average_gb": "10"},
  "module.dns.azurerm_dns_zone.this[0]": {
    "dns_queries": "2000000",
    "tier_scope_usage": {"public_dns_zone": "5", "public_dns_queries": "2"}
  }
}
```

For each tiered meter, `tier_scope_usage` is required for that dimension in
the meter's tier units: total zones for zone meters, **millions of queries**
for DNS queries, and average GB for blob/files capacity. Values must be
consistent for resources sharing a scope and cover their combined known usage.
DNS counts and queries must include both public and private zones across the
subscription. Private query estimates also require a `public_dns_queries`
binding and its complete tier schedule, to establish the shared query boundary.
The first-tier rate is used only when the declared total is within the first
boundary; otherwise the line remains unknown. Per-resource zero is accepted only
when explicitly entered. A quota, absent usage, unknown disk size/tier, or
unmatched resource cannot be substituted with a default.
Blob capacity, public/private DNS zones and public DNS queries are known tiered
meters; if the export has no higher tier for one of them, it remains unknown.

In addition to unknown modeled lines, transactions, data transfers other than
explicit NAT processed GB, DNS requests without an assumption, different
storage tiers, redundancy, reservations, tax, support and discounts remain
excluded. The disk performance confirmation is an operator assertion, not
validated against Azure; separately verify it and the account-wide tier scope.

### Retail prices

The [Azure Retail Prices API](https://learn.microsoft.com/en-us/rest/api/cost-management/retail-prices/azure-retail-prices)
is public and needs no authentication. Separately collect a response, for
example:

```bash
curl -fsSG 'https://prices.azure.com/api/retail/prices' \
  --data-urlencode "currencyCode='USD'" \
  --data-urlencode "\$filter=serviceName eq 'Virtual Machines' and armRegionName eq 'eastus' and armSkuName eq 'Standard_D2s_v3'" \
  > cost-inputs/retail-response.json
```

Wrap the **unaltered** response in `cost-inputs/prices.json`:

```json
{
  "schema_version": 1,
  "source": "azure-retail-prices",
  "collected_at": "2025-02-02T00:00:00Z",
  "response": {"Items": [], "NextPageLink": null}
}
```

Replace `response` with the actual response object and `collected_at` with its
real UTC collection time. An empty Items array with no bindings means prices
are unknown. To gather multiple services, query each relevant product and region
separately, retain **every tier** (do not filter by `tierMinimumUnits`), and
combine their unmodified Items into the wrapper after consuming every page.
Azure DNS meters have an empty region, while Standard NAT Gateway meters use
`Global`; other listed meters use the configured region. Every source query
must include all effective dates and tiers for each selected meter. Any nonempty
`NextPageLink` is rejected. Do not silently drop pages or higher tiers: the
reporter cannot detect a falsely incomplete manually combined export.

The reporter verifies binding, region, currency, service, SKU, product,
unit, consumption type and effective date. VM primary-meter-region
flags are recorded, not required, since valid regional rates may be nonprimary. It rejects
observed rate changes during the estimate period. Pricing data are not signed
or independently authenticated by this tool, and the API may not retain
historical rates. For future periods, the latest rate effective at collection
is projected unchanged, not guaranteed. Non-USD retail rates are indicative.

### Cost Management actuals (optional)

The [Cost Management Query API](https://learn.microsoft.com/en-us/rest/api/cost-management/query/usage?view=rest-cost-management-2025-03-01)
requires an authenticated Azure identity with Cost Management read access at
the resource-group scope. Use `az login` or your organization's approved
Azure CLI identity flow, verify the subscription, and obtain access separately;
this reporter neither reads credentials nor grants access. For example, put
the following exact request into `cost-inputs/query.json`, adjusting dates:

```json
{
  "type": "ActualCost",
  "timeframe": "Custom",
  "timePeriod": {"from": "2025-01-01T00:00:00Z", "to": "2025-01-31T23:59:59Z"},
  "dataset": {
    "granularity": "None",
    "aggregation": {"totalCost": {"name": "PreTaxCost", "function": "Sum"}}
  }
}
```

Use the API's own `from`/`to` semantics; actuals and estimate periods are stored
independently. Collect with the exact resource group scope, e.g.:

```bash
SCOPE='/subscriptions/SUBSCRIPTION-ID/resourceGroups/RESOURCE-GROUP'
az rest --method post \
  --url "https://management.azure.com${SCOPE}/providers/Microsoft.CostManagement/query?api-version=2025-03-01" \
  --headers 'Content-Type=application/json' --body @cost-inputs/query.json \
  --output json > cost-inputs/billing-response.json
```

Do not capture access tokens in the inputs. Only after a successful response,
wrap the **exact request and response** and the actual scope and collection
timestamp as `cost-inputs/billing.json`:

```json
{
  "schema_version": 1,
  "source": "azure-cost-management-query",
  "collected_at": "2025-02-02T00:00:00Z",
  "scope": "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/example",
  "request": {},
  "response": {}
}
```

Replace both empty objects with the recorded request and response. Only an
unfiltered, ungrouped `ActualCost`/`PreTaxCost` sum is accepted. A nonempty
`properties.nextLink`, unexpected columns, multiple rows, or mixed currencies
are errors; no partial pagination is reported as a total. A 204/no rows is
unavailable, not zero. If access is denied or collection fails, omit `BILLING`
or provide an explicit envelope:

```json
{"schema_version": 1, "source": "azure-cost-management-query",
 "collected_at": "2025-02-02T00:00:00Z", "status": "unavailable",
 "reason": "Access denied when collecting the export"}
```

Resource groups may contain unrelated resources or omit charges outside their
scope. The scope and request are operator-declared, not independently verified
against the response. A returned zero is retained only when explicitly returned
by the API; no output implies an invoice is final.

## Generate reports

```bash
make cost-report PREFIX=example INVENTORY=cost-inputs/inventory.json \
  PRICES=cost-inputs/prices.json COST_CONFIG=cost-inputs/config.json \
  BILLING=cost-inputs/billing.json
make test-cost-report
```

Omit `BILLING=...` when unavailable. The command writes
`example-cost-report-v1.json`, `.txt`, and `.csv`, mode `0600`; all are
gitignored. JSON includes input SHA-256 hashes, collection times, pricing
meter/SKU/rate, request/scope, inventory and explicit limitations. The report
does not prove evidence authenticity. Invalid inputs return exit code 2 with an
error. Existing reports may be stale after failure; consume outputs only after a
successful exit. Outputs are individually atomically replaced, not as a
three-file transaction. Keep inputs and reports private.
