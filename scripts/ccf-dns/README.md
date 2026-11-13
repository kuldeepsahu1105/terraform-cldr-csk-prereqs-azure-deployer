# Azure CCF DNS and Caddy toolkit

These are manual Azure CLI operator tools for DNS record sets and generated
Caddy reverse-proxy snippets. Terraform creates the optional public/private
zones and VNet links; these scripts do not create zones, delegation, or
endpoints, and are not invoked by Terraform.

When installed by the opt-in admin VM bootstrap, the toolkit and this README
are placed together in `/opt/csk-dns-toolkit`; invoke scripts by their absolute
path there instead of the repository-relative paths shown in examples below.
The installed copy is bundled from the Terraform checkout and needs no
repository clone or separate toolkit download.

## Ownership and safety

Choose one owner for each DNS record set. Do not run these scripts against
records managed by Terraform or another DNS controller. They manage only the
selected A record sets and do not delete zones or unrelated records.

Both public and private A-record addresses must be supplied with
`--endpoint-ip`. CCF/AWC endpoints are not discovered. The DNS zone name and
resource group are explicit inputs; no zone search is performed. DNS writes
require Azure DNS record-set permissions in the selected zone. The `az` CLI
subscription context is used by default; `--subscription` can select another.

Start with `--dry-run`, which reads the selected zone's A record sets and
prints all intended hostnames without writing DNS, Caddy files, or reloading
services. Matching sets are skipped. Existing A sets with different addresses
or TTLs are not changed unless `--replace-existing` is supplied. Replacement
adds the requested IP before removing the old IPs to avoid an empty-set
interval. Azure CLI/API failures stop execution and are shown to the operator.

DNS synchronization requires Bash, Azure CLI (`az`), and `jq`. Caddy-only
generation requires Bash; writing to the live directory additionally requires
`caddy`, `systemctl`, and permission to write, validate, and reload the service.

## Public CCF records and Caddy

The default public record inventory is `app`, `api`, `hub`, `grafana`,
`prometheus`, `eks-proxy`, `tekton`, `agent`, and `storybook` beneath
`<prefix>.<zone>`.

Preview public A records and the generated Caddy routes:

```bash
scripts/ccf-dns/sync-public-records.sh all \
  --resource-group dns-rg \
  --zone-name ccf.example.com \
  --prefix ccf \
  --endpoint-ip 192.0.2.10 \
  --target internal-traefik.example.net \
  --dry-run
```

`--endpoint-ip` is the public address for the A records. `--target` is the
explicit HTTPS upstream host/IP Caddy will proxy to on port 443. Caddy verifies
upstream TLS by default and sets `tls_server_name` to each public record FQDN.
The insecure TLS option is available only as an explicit exception.

Apply after reviewing the preview by omitting `--dry-run`. To preview or apply
DNS only, use `dns`; to generate only Caddy configuration, use `caddy`.
Repeat `--record LABEL` to select labels instead of the default inventory, or
use repeated full `--fqdn FQDN` values for nested names.
`--prefix` remains required whenever `--record` is supplied, even if full
`--fqdn` values are also supplied; it may be omitted only for `--fqdn`-only
runs.

By default, Caddy writes to `/etc/caddy/Caddyfile.d/ccf.caddyfile`. When writing
to the live directory, it atomically replaces the snippet, validates the main
Caddyfile, then reloads the service once. Validation/reload failures restore
the previous snippet. The main Caddyfile must import the directory, for example:

```caddyfile
import Caddyfile.d/*.caddyfile
```

`--out-dir` can generate reviewable files elsewhere; custom-directory output
does not validate or reload Caddy and must be deployed and activated separately.
`CCF_CADDY_LIVE_DIR`, `CCF_CADDY_MAIN_CONFIG`, and `CCF_CADDY_SERVICE` configure
non-default live installations.

## Private CCF records

Azure Private DNS A records use explicit IPv4 addresses rather than AWS-style
load-balancer alias targets:

```bash
scripts/ccf-dns/sync-private-records.sh dns \
  --resource-group dns-rg \
  --zone-name ccf.internal.example.com \
  --prefix ccf \
  --endpoint-ip 10.42.1.20 \
  --dry-run
```

The private zone must already be linked to the client VNet. Private DNS sync
does not generate Caddy files.

## AWC inventory

The AWC core inventory is `console`, `knox`, and `registry`, beneath
`<prefix>.<zone>`. The Caddy snippet is `awc.caddyfile`:

```bash
scripts/ccf-dns/sync-awc-core.sh all \
  --resource-group dns-rg \
  --zone-name awc.example.com \
  --prefix awc \
  --endpoint-ip 192.0.2.10 \
  --target awc-internal.example.net \
  --dry-run
```

The Data Services wrapper carries the established inventory of 10 services and
29 public hostnames: CAI (3), CDE (3), CDF (4), CDV (2), CDX (2), CLE (3),
COS (2), CSA (2), CSM (6), and CWO (2). Here, DS means Data Services, not
DNSSEC delegation signer records. DNS mode needs only the public endpoint IP;
Caddy/all mode additionally requires one explicit upstream for every service:

```bash
scripts/ccf-dns/sync-awc-data-services.sh all \
  --resource-group dns-rg \
  --zone-name awc.example.com \
  --prefix demo \
  --endpoint-ip 192.0.2.10 \
  --target cai=cai-internal.example.net \
  --target cde=cde-internal.example.net \
  --target cdf=cdf-internal.example.net \
  --target cdv=cdv-internal.example.net \
  --target cdx=cdx-internal.example.net \
  --target cle=cle-internal.example.net \
  --target cos=cos-internal.example.net \
  --target csa=csa-internal.example.net \
  --target csm=csm-internal.example.net \
  --target cwo=cwo-internal.example.net \
  --dry-run
```

The wrapper writes one `awc-ds-<service>.caddyfile` per service and, for the
live directory, validates the full configuration and reloads Caddy once after
all snippets are generated.
