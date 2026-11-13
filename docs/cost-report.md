# Offline Azure cost reports

The separate `make cost-report` workflow consumes **saved local evidence**. It
does not call Azure, Terraform, or create resources. Python 3.9+ is sufficient.
It is based on the AWS deployer's offline v1 reporting workflow, adapted to
Azure Retail Prices and Cost Management. The existing Terraform assumptions
artifact and outputs remain unchanged.

The estimator currently prices only this repository's Canonical Ubuntu admin VM
compute, assuming continuous operation. It does **not** price VM disks, NAT,
public IPs, Bastion, storage, DNS, traffic, taxes or any other resources.
Unsupported resources remain in the inventory; the priced subtotal is always
incomplete and `complete_total` is null. A missing VM binding, unknown image or
region means an unknown line, not a free VM; the priced subtotal is null when
no lines are priced. It is not a full AWS feature
equivalent or a quote. Actuals are an independent resource-group-wide observed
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
  }
}
```

The estimate interval has an inclusive start and exclusive end. Decimal rate
and amount strings preserve precision, while displayed amounts round each line
to cents. No assumed 730-hour month is used. Use `{}` for
`vm_price_bindings` when prices are unavailable.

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
real UTC collection time. An empty Items array with no bindings means all VM
prices are unknown. For multiple VM sizes, query an appropriately narrow
filter covering the desired sizes. Any nonempty `NextPageLink` is rejected:
narrow the filter or separately collect all pages and combine their unmodified
Items into one response with a null final NextPageLink. Do not silently drop
pages. The reporter verifies binding, region, currency, service, SKU, product,
unit, consumption type, tier zero and effective date; the primary-meter-region
flag is recorded, not required, since valid regional rates may be nonprimary. It rejects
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
