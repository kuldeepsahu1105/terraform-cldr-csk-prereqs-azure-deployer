#!/usr/bin/env bash
set -euo pipefail

SCOPE=""
MODE=""
RESOURCE_GROUP=""
ZONE_NAME=""
PREFIX=""
ZONE_APEX=false
ENDPOINT_IP=""
TARGET=""
TTL=300
DRY_RUN=false
REPLACE_EXISTING=false
TLS_INSECURE_SKIP_VERIFY=false
DEFER_RELOAD=false
OUT_DIR="${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}"
CADDY_FILE="ccf.caddyfile"
CADDY_MAIN_CONFIG="${CCF_CADDY_MAIN_CONFIG:-/etc/caddy/Caddyfile}"
CADDY_SERVICE="${CCF_CADDY_SERVICE:-caddy}"
SUBSCRIPTION=""
RECORD_LABELS=()
RECORD_FQDNS=()
RECORD_NAMES=()
DEFAULT_RECORD_LABELS=(app api hub grafana prometheus eks-proxy tekton agent storybook)
CADDY_TEMPORARY=""
CADDY_BACKUP=""

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup() {
  [[ -z "$CADDY_TEMPORARY" ]] || rm -f "$CADDY_TEMPORARY"
  [[ -z "$CADDY_BACKUP" ]] || rm -f "$CADDY_BACKUP"
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Manage Azure public/private DNS A records and generate public Caddy routes.

Usage:
  sync-azure-records.sh <public|private> <dns|caddy|all> [options]

Required:
  --resource-group NAME   Resource group containing the DNS zone
  --zone-name DOMAIN      Exact Azure DNS zone name
  --prefix LABEL          Required with --record/default labels; optional for
                          --fqdn-only runs

Required by mode:
  dns:    --endpoint-ip IPv4
  caddy:  --target HOSTNAME
  all:    --endpoint-ip IPv4 --target HOSTNAME (public scope only)

Options:
  --record LABEL          Service label; repeat to replace the CCF defaults
  --zone-apex             Place labels directly beneath --zone-name, without
                          an additional --prefix
  --fqdn DOMAIN           Full record name; repeat for nested/AWC aliases
  --ttl SECONDS           A-record TTL (default: 300)
  --replace-existing      Replace other IPs already in each selected A set
  --subscription ID       Azure subscription (default: current az account)
  --out-dir DIR           Caddy snippet directory
  --caddy-file NAME       Generated snippet name (default: ccf.caddyfile)
  --caddy-main-config FILE Main Caddyfile validated before reload
  --caddy-service NAME    systemd service to reload (default: caddy)
  --tls-insecure-skip-verify
                          Explicitly disable upstream TLS certificate checks
  --defer-reload          Do not reload; for wrappers creating multiple files
  --dry-run               Read and preview without DNS writes or Caddy changes
  -h, --help              Show this help

The public/private endpoint IP is always supplied by the operator. These
scripts do not discover endpoints or manage zones/delegation. Review a dry-run
first. Existing A sets with different addresses are left untouched unless
--replace-existing is supplied. Do not manage the same records with Terraform.
EOF
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."
}

lowercase() {
  printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z'
}

normalize_domain() {
  lowercase "${1%.}"
}

validate_domain() {
  local domain="$1"
  [[ ${#domain} -le 253 &&
     "$domain" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
    || die "Invalid DNS name: $domain"
}

validate_label() {
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || die "Invalid DNS label: $1"
}

validate_ipv4() {
  local ip="$1" octet
  local -a octets
  IFS='.' read -r -a octets <<< "$ip"
  [[ "${#octets[@]}" -eq 4 ]] || die "Invalid IPv4 address: $ip"
  for octet in "${octets[@]}"; do
    [[ "$octet" =~ ^[0-9]{1,3}$ ]] || die "Invalid IPv4 address: $ip"
    ((10#$octet <= 255)) || die "Invalid IPv4 address: $ip"
  done
}

validate_target() {
  local target
  target="$(normalize_domain "$1")"
  if [[ "$target" =~ ^[0-9.]+$ ]]; then
    validate_ipv4 "$target"
  else
    validate_domain "$target"
  fi
  TARGET="$target"
}

azure_cli() {
  if [[ -n "$SUBSCRIPTION" ]]; then
    command az "$@" --subscription "$SUBSCRIPTION"
  else
    command az "$@"
  fi
}

append_record_name() {
  local fqdn="$1" existing
  validate_domain "$fqdn"
  [[ "$fqdn" == "$ZONE_NAME" || "$fqdn" == *."$ZONE_NAME" ]] \
    || die "Record ${fqdn} is outside zone ${ZONE_NAME}."
  for existing in "${RECORD_NAMES[@]}"; do
    [[ "$existing" == "$fqdn" ]] && return
  done
  RECORD_NAMES+=("$fqdn")
}

build_record_names() {
  RECORD_NAMES=()
  local label
  for label in "${RECORD_LABELS[@]}"; do
    if "$ZONE_APEX"; then
      append_record_name "${label}.${ZONE_NAME}"
    else
      append_record_name "${label}.${PREFIX}.${ZONE_NAME}"
    fi
  done
  for label in "${RECORD_FQDNS[@]}"; do
    append_record_name "$label"
  done
}

record_set_command() {
  if [[ "$SCOPE" == "private" ]]; then
    printf '%s\0' network private-dns record-set a
  else
    printf '%s\0' network dns record-set a
  fi
}

az_record_set() {
  local -a command_args=()
  while IFS= read -r -d '' arg; do command_args+=("$arg"); done < <(record_set_command)
  azure_cli "${command_args[@]}" "$@"
}

record_action() {
  local relative="$1" records="$2" ips ttl count set_count has_target
  ips="$(jq -r --arg name "$relative" \
    '.[] | select((.name | ascii_downcase) == ($name | ascii_downcase)) | .aRecords[]?.ipv4Address' \
    <<< "$records")"
  count="$(printf '%s\n' "$ips" | awk 'NF { n++ } END { print n+0 }')"
  set_count="$(jq -r --arg name "$relative" \
    '[.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))] | length' \
    <<< "$records")"
  ttl="$(jq -r --arg name "$relative" \
    '[.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))][0].ttl // empty' \
    <<< "$records")"
  has_target=false
  if grep -Fxq "$ENDPOINT_IP" <<< "$ips"; then has_target=true; fi

  if [[ "$set_count" -eq 0 ]]; then
    printf 'CREATE'
  elif [[ "$count" -eq 1 && "$has_target" == true && "$ttl" == "$TTL" ]]; then
    printf 'SKIP'
  else
    printf 'REPLACE'
  fi
}

sync_dns() {
  command -v az >/dev/null 2>&1 || die "'az' (Azure CLI) is required."
  command -v jq >/dev/null 2>&1 || die "'jq' is required."
  local records
  records="$(az_record_set list --resource-group "$RESOURCE_GROUP" --zone-name "$ZONE_NAME" --output json)"

  local fqdn relative action zone_id api_version etag body encoded_name metadata
  if ! "$DRY_RUN"; then
    for fqdn in "${RECORD_NAMES[@]}"; do
      relative="${fqdn%.$ZONE_NAME}"
      [[ "$relative" == "$fqdn" ]] && relative="@"
      action="$(record_action "$relative" "$records")"
      if [[ "$action" == "REPLACE" ]]; then
        "$REPLACE_EXISTING" \
          || die "${fqdn} conflicts with its existing A record set; no changes were applied. Review --dry-run and pass --replace-existing to replace it."
        if jq -e --arg name "$relative" '[.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))][0] | (.isAutoRegistered == true or (.targetResource.id // "") != "")' <<< "$records" >/dev/null; then
          die "${fqdn} is an auto-registered or Azure alias record; refusing replacement. No changes were applied."
        fi
        etag="$(jq -r --arg name "$relative" '[.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))][0].etag // empty' <<< "$records")"
        [[ -n "$etag" ]] || die "${fqdn} has no ETag; refusing an unsafe replacement. No changes were applied."
      fi
    done
    if [[ "$SCOPE" == "private" ]]; then
      zone_id="$(azure_cli network private-dns zone show --resource-group "$RESOURCE_GROUP" --name "$ZONE_NAME" --query id --output tsv)"
      api_version="2018-09-01"
    else
      zone_id="$(azure_cli network dns zone show --resource-group "$RESOURCE_GROUP" --name "$ZONE_NAME" --query id --output tsv)"
      api_version="2018-05-01"
    fi
    [[ "$zone_id" == /subscriptions/*/resourceGroups/*/providers/Microsoft.Network/* ]] \
      || die "Azure returned an invalid zone ID; no changes were applied."
  fi

  for fqdn in "${RECORD_NAMES[@]}"; do
    relative="${fqdn%.$ZONE_NAME}"
    [[ "$relative" == "$fqdn" ]] && relative="@"
    action="$(record_action "$relative" "$records")"
    if [[ "$action" == "SKIP" ]]; then
      log "[SKIP] ${fqdn} already A ${ENDPOINT_IP} TTL ${TTL}"
      continue
    fi
    log "[${action}] ${fqdn} -> A ${ENDPOINT_IP} TTL ${TTL}"
    if "$DRY_RUN"; then
      if [[ "$action" == "REPLACE" && "$REPLACE_EXISTING" != true ]]; then
        log "  dry-run: replacement requires --replace-existing; no change submitted"
      else
        log "  dry-run: no change submitted"
      fi
      continue
    fi
    if [[ "$action" == "REPLACE" && "$REPLACE_EXISTING" != true ]]; then
      die "${fqdn} already has a different A record set; review --dry-run and pass --replace-existing to replace it."
    fi

    encoded_name="$(jq -rn --arg name "$relative" '$name | @uri')"
    metadata="$(jq -c --arg name "$relative" '[.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))][0].metadata // {}' <<< "$records")"
    if [[ "$SCOPE" == "private" ]]; then
      body="$(jq -cn --arg ip "$ENDPOINT_IP" --argjson ttl "$TTL" --argjson metadata "$metadata" '{properties: {ttl: $ttl, aRecords: [{ipv4Address: $ip}], metadata: $metadata}}')"
    else
      body="$(jq -cn --arg ip "$ENDPOINT_IP" --argjson ttl "$TTL" --argjson metadata "$metadata" '{properties: {TTL: $ttl, ARecords: [{ipv4Address: $ip}], metadata: $metadata}}')"
    fi
    if [[ "$action" == "CREATE" ]]; then
      azure_cli rest --method put --uri "${zone_id}/A/${encoded_name}?api-version=${api_version}" \
        --headers "If-None-Match=*" --body "$body" --output none
    else
      etag="$(jq -r --arg name "$relative" '[.[] | select((.name | ascii_downcase) == ($name | ascii_downcase))][0].etag' <<< "$records")"
      azure_cli rest --method put --uri "${zone_id}/A/${encoded_name}?api-version=${api_version}" \
        --headers "If-Match=${etag}" --body "$body" --output none
    fi
  done

  if "$DRY_RUN"; then
    printf '\nDNS summary (dry-run; no changes applied)\n'
  else
    printf '\nDNS provisioning summary\n'
  fi
  printf 'Zone: %s %s (resource group %s)\nTarget: A -> %s TTL %s\n' \
    "$SCOPE" "$ZONE_NAME" "$RESOURCE_GROUP" "$ENDPOINT_IP" "$TTL"
  for fqdn in "${RECORD_NAMES[@]}"; do printf '  %s  A %s\n' "$fqdn" "$ENDPOINT_IP"; done
}

write_caddy_block() {
  local fqdn="$1"
  cat <<EOF
${fqdn} {
    reverse_proxy https://${TARGET}:443 {
        header_up Host ${fqdn}
        header_up X-Forwarded-Proto https
        transport http {
            tls
            tls_server_name ${fqdn}
EOF
  if "$TLS_INSECURE_SKIP_VERIFY"; then printf '            tls_insecure_skip_verify\n'; fi
  cat <<'EOF'
        }
    }
}

EOF
}

restore_caddy_file() {
  local file="$1" backup="$2" had_file="$3"
  if [[ "$had_file" == true ]]; then
    mv "$backup" "$file"
  else
    rm -f "$file"
  fi
}

generate_caddy() {
  local file="${OUT_DIR%/}/${CADDY_FILE}"
  if "$DRY_RUN"; then
    log "[DRY-RUN] would write ${file}; no DNS writes, file writes, or reloads"
  else
    local live=false
    if [[ "${OUT_DIR%/}" == "${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}" ]] && ! "$DEFER_RELOAD"; then
      command -v caddy >/dev/null 2>&1 || die "'caddy' is required for live configuration."
      command -v systemctl >/dev/null 2>&1 || die "'systemctl' is required for live configuration."
      live=true
    fi
    mkdir -p "$OUT_DIR"
    local had_file=false fqdn
    CADDY_TEMPORARY="$(mktemp "${OUT_DIR%/}/.${CADDY_FILE}.XXXXXX")"
    CADDY_BACKUP="$(mktemp "${OUT_DIR%/}/.${CADDY_FILE}.backup.XXXXXX")"
    if [[ -f "$file" ]]; then
      cp -p "$file" "$CADDY_BACKUP"
      had_file=true
    else
      rm -f "$CADDY_BACKUP"
      CADDY_BACKUP=""
    fi
    for fqdn in "${RECORD_NAMES[@]}"; do write_caddy_block "$fqdn" >> "$CADDY_TEMPORARY"; done
    chmod 0644 "$CADDY_TEMPORARY"
    mv "$CADDY_TEMPORARY" "$file"
    CADDY_TEMPORARY=""

    if "$live"; then
      if ! caddy validate --config "$CADDY_MAIN_CONFIG"; then
        restore_caddy_file "$file" "$CADDY_BACKUP" "$had_file"
        CADDY_BACKUP=""
        die "Caddy validation failed; restored the previous snippet."
      fi
      if ! systemctl reload "$CADDY_SERVICE"; then
        restore_caddy_file "$file" "$CADDY_BACKUP" "$had_file"
        CADDY_BACKUP=""
        if ! caddy validate --config "$CADDY_MAIN_CONFIG" || ! systemctl reload "$CADDY_SERVICE"; then
          die "Caddy reload failed and the previous snippet was restored, but service recovery also failed."
        fi
        die "Caddy reload failed; restored the previous snippet and reloaded the prior configuration."
      fi
    fi
    [[ -z "$CADDY_BACKUP" ]] || rm -f "$CADDY_BACKUP"
    CADDY_BACKUP=""
    log "Wrote ${file}."
  fi

  if "$DRY_RUN"; then printf '\nCaddy summary (dry-run; no changes applied)\n'; else printf '\nCaddy provisioning summary\n'; fi
  printf 'File: %s\nTarget: reverse_proxy -> https://%s:443\n' "$file" "$TARGET"
  local fqdn
  for fqdn in "${RECORD_NAMES[@]}"; do printf '  %s  https://%s:443\n' "$fqdn" "$TARGET"; done
}

main() {
  [[ $# -ge 2 ]] || { usage >&2; exit 1; }
  SCOPE="$1"
  MODE="$2"
  shift 2
  [[ "$SCOPE" == "public" || "$SCOPE" == "private" ]] || die "Scope must be public or private."
  [[ "$MODE" == "dns" || "$MODE" == "caddy" || "$MODE" == "all" ]] || die "Mode must be dns, caddy, or all."
  [[ "$SCOPE" == "public" || "$MODE" == "dns" ]] || die "Caddy mode is supported only with public DNS."

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --resource-group) require_value "$@"; RESOURCE_GROUP="$2"; shift 2 ;;
      --zone-name) require_value "$@"; ZONE_NAME="$2"; shift 2 ;;
      --prefix) require_value "$@"; PREFIX="$2"; shift 2 ;;
      --zone-apex) ZONE_APEX=true; shift ;;
      --endpoint-ip) require_value "$@"; ENDPOINT_IP="$2"; shift 2 ;;
      --target) require_value "$@"; TARGET="$2"; shift 2 ;;
      --record) require_value "$@"; RECORD_LABELS+=("$2"); shift 2 ;;
      --fqdn) require_value "$@"; RECORD_FQDNS+=("$2"); shift 2 ;;
      --ttl) require_value "$@"; TTL="$2"; shift 2 ;;
      --replace-existing) REPLACE_EXISTING=true; shift ;;
      --subscription) require_value "$@"; SUBSCRIPTION="$2"; shift 2 ;;
      --out-dir) require_value "$@"; OUT_DIR="$2"; shift 2 ;;
      --caddy-file) require_value "$@"; CADDY_FILE="$2"; shift 2 ;;
      --caddy-main-config) require_value "$@"; CADDY_MAIN_CONFIG="$2"; shift 2 ;;
      --caddy-service) require_value "$@"; CADDY_SERVICE="$2"; shift 2 ;;
      --tls-insecure-skip-verify) TLS_INSECURE_SKIP_VERIFY=true; shift ;;
      --defer-reload) DEFER_RELOAD=true; shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done

  [[ -n "$RESOURCE_GROUP" ]] || die "--resource-group is required."
  [[ -n "$ZONE_NAME" ]] || die "--zone-name is required."
  ZONE_NAME="$(normalize_domain "$ZONE_NAME")"
  validate_domain "$ZONE_NAME"
  PREFIX="$(lowercase "$PREFIX")"
  if "$ZONE_APEX" && [[ -n "$PREFIX" ]]; then
    die "--zone-apex and --prefix cannot be combined."
  fi
  if ! "$ZONE_APEX" && [[ "${#RECORD_LABELS[@]}" -gt 0 || "${#RECORD_FQDNS[@]}" -eq 0 ]]; then
    [[ -n "$PREFIX" ]] || die "--prefix is required when using --record or the default record list."
    validate_label "$PREFIX"
  fi
  if [[ "${#RECORD_LABELS[@]}" -eq 0 && "${#RECORD_FQDNS[@]}" -eq 0 ]]; then
    RECORD_LABELS=("${DEFAULT_RECORD_LABELS[@]}")
  fi
  local label index
  for label in "${RECORD_LABELS[@]}"; do validate_label "$label"; done
  for index in "${!RECORD_FQDNS[@]}"; do
    RECORD_FQDNS[$index]="$(normalize_domain "${RECORD_FQDNS[$index]}")"
  done
  build_record_names
  [[ "$TTL" =~ ^[1-9][0-9]*$ ]] || die "--ttl must be a positive integer."
  [[ "$CADDY_FILE" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "$CADDY_FILE" != *..* ]] \
    || die "--caddy-file must be a simple file name."
  if [[ "$MODE" == "dns" || "$MODE" == "all" ]]; then
    [[ -n "$ENDPOINT_IP" ]] || die "--endpoint-ip is required for $MODE mode."
    validate_ipv4 "$ENDPOINT_IP"
  fi
  if [[ "$MODE" == "caddy" || "$MODE" == "all" ]]; then
    [[ -n "$TARGET" ]] || die "--target is required for $MODE mode."
    validate_target "$TARGET"
    if "$TLS_INSECURE_SKIP_VERIFY"; then
      printf 'WARNING: upstream TLS certificate verification is disabled by explicit request.\n' >&2
    fi
  fi

  case "$MODE" in
    dns) sync_dns ;;
    caddy) generate_caddy ;;
    all) sync_dns; generate_caddy ;;
  esac
}

main "$@"
