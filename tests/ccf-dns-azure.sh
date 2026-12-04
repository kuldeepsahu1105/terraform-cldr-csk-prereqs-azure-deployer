#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "$TMP_DIR/bin" "$TMP_DIR/output"
export AZ_LOG="$TMP_DIR/az.log"
export AZ_RECORDS='[]'
export CADDY_LOG="$TMP_DIR/caddy.log"
export SYSTEMCTL_LOG="$TMP_DIR/systemctl.log"

cat > "$TMP_DIR/bin/az" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$AZ_LOG"
case " $* " in
  *" list "*) printf '%s\n' "${AZ_RECORDS:-[]}" ;;
  *" network private-dns zone show "*) printf '%s\n' "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/dns-rg/providers/Microsoft.Network/privateDnsZones/example.com" ;;
  *" zone show "*) printf '%s\n' "/subscriptions/11111111-1111-1111-1111-111111111111/resourceGroups/dns-rg/providers/Microsoft.Network/dnsZones/example.com" ;;
  *" rest --method put "*) [[ "${AZ_REST_FAIL:-0}" == 0 ]] ;;
esac
EOF
cat > "$TMP_DIR/bin/caddy" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$CADDY_LOG"
[[ "${CADDY_VALIDATE_STATUS:-0}" -eq 0 ]]
EOF
cat > "$TMP_DIR/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
EOF
chmod +x "$TMP_DIR/bin/az" "$TMP_DIR/bin/caddy" "$TMP_DIR/bin/systemctl"
export PATH="$TMP_DIR/bin:$PATH"

assert_contains() {
  grep -Fq -- "$2" "$1" || { printf 'Expected "%s" in %s\n' "$2" "$1" >&2; exit 1; }
}

assert_not_contains() {
  [[ ! -e "$1" ]] && return 0
  if grep -Fq -- "$2" "$1"; then
    printf 'Did not expect "%s" in %s\n' "$2" "$1" >&2
    exit 1
  fi
}

PUBLIC_ARGS=(--resource-group dns-rg --zone-name example.com --prefix ccf --endpoint-ip 192.0.2.10)

: > "$AZ_LOG"
"$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" --dry-run > "$TMP_DIR/dry-run.txt"
assert_contains "$TMP_DIR/dry-run.txt" "DNS summary (dry-run; no changes applied)"
assert_contains "$TMP_DIR/dry-run.txt" "app.ccf.example.com"
assert_not_contains "$AZ_LOG" " create "

: > "$AZ_LOG"
"$ROOT/scripts/ccf-dns/sync-private-records.sh" dns \
  --resource-group private-rg --zone-name internal.example.com \
  --prefix ccf --endpoint-ip 10.0.0.5 --dry-run > "$TMP_DIR/private.txt"
assert_contains "$AZ_LOG" "network private-dns record-set a list"
assert_contains "$TMP_DIR/private.txt" "app.ccf.internal.example.com"
assert_not_contains "$AZ_LOG" " add-record "

: > "$AZ_LOG"
"$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" > "$TMP_DIR/create.txt"
assert_contains "$AZ_LOG" "network dns zone show"
assert_contains "$AZ_LOG" "rest --method put"
assert_contains "$AZ_LOG" "If-None-Match=*"

: > "$AZ_LOG"
"$ROOT/scripts/ccf-dns/sync-private-records.sh" dns "${PUBLIC_ARGS[@]}" --record app > "$TMP_DIR/private-create.txt"
assert_contains "$AZ_LOG" "privateDnsZones/example.com/A/app.ccf?api-version=2018-09-01"
assert_contains "$AZ_LOG" '"ttl":300,"aRecords":[{"ipv4Address":"192.0.2.10"}]'
assert_contains "$AZ_LOG" "If-None-Match=*"

export AZ_RECORDS='[{"name":"app.ccf","ttl":300,"aRecords":[{"ipv4Address":"198.51.100.4"}]}]'
: > "$AZ_LOG"
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" > "$TMP_DIR/conflict.txt" 2>&1; then
  printf 'Conflicting A records must require --replace-existing.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/conflict.txt" "--replace-existing"
assert_not_contains "$AZ_LOG" "rest --method put"

: > "$AZ_LOG"
export AZ_RECORDS='[{"name":"api.ccf","ttl":300,"aRecords":[{"ipv4Address":"198.51.100.4"}]}]'
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns \
  --resource-group dns-rg --zone-name example.com --prefix ccf \
  --endpoint-ip 192.0.2.10 --record app --record api \
  > "$TMP_DIR/later-conflict.txt" 2>&1; then
  printf 'All selected records must be preflighted before writes.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/later-conflict.txt" "no changes were applied"
assert_not_contains "$AZ_LOG" "rest --method put"

: > "$AZ_LOG"
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns \
  --resource-group dns-rg --zone-name example.com --endpoint-ip 192.0.2.10 \
  --record app --fqdn nested.ccf.example.com --dry-run \
  > "$TMP_DIR/missing-prefix.txt" 2>&1; then
  printf 'Combining --record and --fqdn must still require --prefix.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/missing-prefix.txt" "--prefix is required"
assert_not_contains "$AZ_LOG" " list "

: > "$AZ_LOG"
LONG_LABEL="$(printf '%063d' 0 | tr '0' 'a')"
LONG_ZONE="${LONG_LABEL}.${LONG_LABEL}.${LONG_LABEL}.com"
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns \
  --resource-group dns-rg --zone-name "$LONG_ZONE" --prefix "$LONG_LABEL" \
  --endpoint-ip 192.0.2.10 --record "$LONG_LABEL" --dry-run \
  > "$TMP_DIR/invalid-generated-name.txt" 2>&1; then
  printf 'Invalid generated FQDNs must be rejected before DNS reads or writes.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/invalid-generated-name.txt" "Invalid DNS name"
assert_not_contains "$AZ_LOG" " list "

: > "$AZ_LOG"
export AZ_RECORDS='[{"name":"app.ccf","ttl":300,"etag":"version-1","metadata":{"owner":"example"},"aRecords":[{"ipv4Address":"198.51.100.4"}]}]'
"$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" \
  --replace-existing --record app > "$TMP_DIR/replace.txt"
assert_contains "$AZ_LOG" "If-Match=version-1"
assert_contains "$AZ_LOG" '"owner":"example"'

: > "$AZ_LOG"
export AZ_RECORDS='[{"name":"app.ccf","ttl":300,"aRecords":[{"ipv4Address":"198.51.100.4"}]}]'
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" \
  --replace-existing --record app > "$TMP_DIR/missing-etag.txt" 2>&1; then
  printf 'Replacement without an ETag must be rejected.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/missing-etag.txt" "no ETag"
assert_not_contains "$AZ_LOG" "rest --method put"

: > "$AZ_LOG"
export AZ_RECORDS='[{"name":"app.ccf","ttl":300,"etag":"version-1","targetResource":{"id":"/alias"},"aRecords":[]}]'
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" \
  --replace-existing --record app > "$TMP_DIR/alias-conflict.txt" 2>&1; then
  printf 'Azure alias records must not be replaced.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/alias-conflict.txt" "alias record"
assert_not_contains "$AZ_LOG" "rest --method put"

: > "$AZ_LOG"
export AZ_RECORDS='[{"name":"app.ccf","ttl":300,"etag":"version-1","isAutoRegistered":true,"aRecords":[{"ipv4Address":"198.51.100.4"}]}]'
if "$ROOT/scripts/ccf-dns/sync-private-records.sh" dns "${PUBLIC_ARGS[@]}" \
  --replace-existing --record app > "$TMP_DIR/autoreg-conflict.txt" 2>&1; then
  printf 'Auto-registered records must not be replaced.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/autoreg-conflict.txt" "auto-registered"
assert_not_contains "$AZ_LOG" "rest --method put"

: > "$AZ_LOG"
export AZ_RECORDS='[]' AZ_REST_FAIL=1
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" \
  --record app > "$TMP_DIR/race.txt" 2>&1; then
  printf 'A failed conditional write must fail the operation.\n' >&2
  exit 1
fi
assert_not_contains "$TMP_DIR/race.txt" "DNS provisioning summary"
unset AZ_REST_FAIL

: > "$AZ_LOG"
export AZ_RECORDS='[]'
"$ROOT/scripts/ccf-dns/sync-public-records.sh" dns \
  --resource-group dns-rg --zone-name ccfazure.test.example.com --zone-apex \
  --endpoint-ip 192.0.2.10 --record app --dry-run > "$TMP_DIR/zone-apex.txt"
assert_contains "$TMP_DIR/zone-apex.txt" "app.ccfazure.test.example.com"
assert_not_contains "$AZ_LOG" "rest --method put"

if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns "${PUBLIC_ARGS[@]}" \
  --zone-apex --dry-run > "$TMP_DIR/ambiguous-prefix.txt" 2>&1; then
  printf 'Combining --zone-apex and --prefix must be rejected.\n' >&2
  exit 1
fi

: > "$AZ_LOG"
if "$ROOT/scripts/ccf-dns/sync-public-records.sh" dns \
  --resource-group dns-rg --zone-name example.com --prefix ccf --endpoint-ip 999.0.0.1 \
  --dry-run > "$TMP_DIR/invalid-ip.txt" 2>&1; then
  printf 'Invalid IPv4 addresses must be rejected.\n' >&2
  exit 1
fi
assert_not_contains "$AZ_LOG" " list "

"$ROOT/scripts/ccf-dns/sync-awc-core.sh" caddy \
  --resource-group dns-rg --zone-name example.com --prefix awc \
  --target internal.example.net --out-dir "$TMP_DIR/output" --dry-run \
  > "$TMP_DIR/awc-core.txt"
assert_contains "$TMP_DIR/awc-core.txt" "console.awc.example.com"
assert_contains "$TMP_DIR/awc-core.txt" "knox.awc.example.com"
assert_contains "$TMP_DIR/awc-core.txt" "registry.awc.example.com"
assert_contains "$TMP_DIR/awc-core.txt" "awc.caddyfile"
[[ ! -e "$TMP_DIR/output/awc.caddyfile" ]]

"$ROOT/scripts/ccf-dns/sync-public-records.sh" caddy \
  --resource-group dns-rg --zone-name example.com --prefix ccf \
  --target internal.example.net --record app \
  --out-dir "$TMP_DIR/output" > "$TMP_DIR/caddy-file.txt"
assert_contains "$TMP_DIR/output/ccf.caddyfile" "tls_server_name app.ccf.example.com"
assert_not_contains "$TMP_DIR/output/ccf.caddyfile" "tls_insecure_skip_verify"

"$ROOT/scripts/ccf-dns/sync-awc-data-services.sh" dns \
  --resource-group dns-rg --zone-name example.com --prefix demo \
  --endpoint-ip 192.0.2.20 --dry-run > "$TMP_DIR/awc-ds.txt"
record_count="$(grep -c '^  .* A 192\.0\.2\.20$' "$TMP_DIR/awc-ds.txt")"
[[ "$record_count" -eq 29 ]] || { printf 'Expected 29 AWC Data Services records, got %s\n' "$record_count" >&2; exit 1; }

DS_TARGETS=(
  --target cai=cai.example.net
  --target cde=cde.example.net
  --target cdf=cdf.example.net
  --target cdv=cdv.example.net
  --target cdx=cdx.example.net
  --target cle=cle.example.net
  --target cos=cos.example.net
  --target csa=csa.example.net
  --target csm=csm.example.net
  --target cwo=cwo.example.net
)
"$ROOT/scripts/ccf-dns/sync-awc-data-services.sh" caddy \
  --resource-group dns-rg --zone-name example.com --prefix demo \
  --out-dir "$TMP_DIR/output" --dry-run "${DS_TARGETS[@]}" > "$TMP_DIR/awc-ds-caddy.txt"
assert_contains "$TMP_DIR/awc-ds-caddy.txt" "awc-ds-cai.caddyfile"
assert_contains "$TMP_DIR/awc-ds-caddy.txt" "awc-ds-cwo.caddyfile"
assert_contains "$TMP_DIR/awc-ds-caddy.txt" "demo-csm-kafka-0-broker.demo-csm-cluster.example.com"

mkdir -p "$TMP_DIR/live"
printf 'previous snippet\n' > "$TMP_DIR/live/ccf.caddyfile"
export CCF_CADDY_LIVE_DIR="$TMP_DIR/live"
export CADDY_VALIDATE_STATUS=1
if "$ROOT/scripts/ccf-dns/sync-azure-records.sh" public caddy \
  --resource-group dns-rg --zone-name example.com --prefix ccf \
  --target internal.example.net --record app \
  --out-dir "$TMP_DIR/live" --caddy-file ccf.caddyfile > "$TMP_DIR/caddy-failure.txt" 2>&1; then
  printf 'Caddy validation failure must stop live activation.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/live/ccf.caddyfile" "previous snippet"
assert_not_contains "$SYSTEMCTL_LOG" "reload"

mkdir -p "$TMP_DIR/ds-live"
printf 'previous cai snippet\n' > "$TMP_DIR/ds-live/awc-ds-cai.caddyfile"
export CCF_CADDY_LIVE_DIR="$TMP_DIR/ds-live"
if "$ROOT/scripts/ccf-dns/sync-awc-data-services.sh" caddy \
  --resource-group dns-rg --zone-name example.com --prefix demo \
  "${DS_TARGETS[@]}" > "$TMP_DIR/awc-ds-caddy-failure.txt" 2>&1; then
  printf 'AWC Data Services validation failure must stop live activation.\n' >&2
  exit 1
fi
assert_contains "$TMP_DIR/ds-live/awc-ds-cai.caddyfile" "previous cai snippet"
[[ ! -e "$TMP_DIR/ds-live/awc-ds-cwo.caddyfile" ]]
assert_not_contains "$SYSTEMCTL_LOG" "reload"

printf 'Azure DNS/Caddy toolkit tests passed.\n'
