#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODE=""
RESOURCE_GROUP=""
ZONE_NAME=""
PREFIX=""
ENDPOINT_IP=""
TTL=300
OUT_DIR="${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}"
CADDY_MAIN_CONFIG="${CCF_CADDY_MAIN_CONFIG:-/etc/caddy/Caddyfile}"
CADDY_SERVICE="${CCF_CADDY_SERVICE:-caddy}"
SUBSCRIPTION=""
DRY_RUN=false
REPLACE_EXISTING=false
TLS_INSECURE_SKIP_VERIFY=false
TARGET_SERVICES=()
TARGET_HOSTS=()
SERVICES=(cai cde cdf cdv cdx cle cos csa csm cwo)
STAGING_DIR=""
BACKUP_DIR=""

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
cleanup_batch() {
  [[ -z "$STAGING_DIR" ]] || rm -rf "$STAGING_DIR"
  [[ -z "$BACKUP_DIR" ]] || rm -rf "$BACKUP_DIR"
}
trap cleanup_batch EXIT

usage() {
  cat <<'EOF'
Manage the established AWC Data Services public DNS and Caddy inventory.

Usage:
  sync-awc-data-services.sh <dns|caddy|all> [options]

The inventory is 10 service groups and 29 public hostnames:
cai (3), cde (3), cdf (4), cdv (2), cdx (2), cle (3), cos (2),
csa (2), csm (6), and cwo (2). Here DS means Data Services, not DNSSEC.

Required:
  --resource-group NAME   Azure DNS zone resource group
  --zone-name DOMAIN      Exact public Azure DNS zone
  --prefix LABEL          Environment/cluster prefix

Required by mode:
  dns:    --endpoint-ip IPv4
  caddy:  one --target SERVICE=HOSTNAME for each of the 10 services
  all:    --endpoint-ip IPv4 and all 10 targets

Options:
  --target SERVICE=HOSTNAME  Repeat once per service for Caddy
  --ttl SECONDS              A-record TTL (default: 300)
  --replace-existing         Replace other A-record addresses
  --subscription ID          Azure subscription (default: current az account)
  --out-dir DIR              Caddy snippet directory
  --caddy-main-config FILE   Main Caddyfile to validate before reload
  --caddy-service NAME       systemd service to reload (default: caddy)
  --tls-insecure-skip-verify Explicitly disable upstream TLS verification
  --dry-run                  Preview without DNS writes, file writes, or reload
  -h, --help                 Show this help

The DNS endpoint address and all service upstream hosts are operator-supplied;
the script performs no endpoint discovery. Start with --dry-run.
EOF
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."
}

is_service() {
  local candidate="$1" service
  for service in "${SERVICES[@]}"; do [[ "$candidate" == "$service" ]] && return 0; done
  return 1
}

records_for() {
  local service="$1"
  case "$service" in
    cai)
      printf '%s\n' "console-${PREFIX}-cai.apps.${PREFIX}-cai-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cai-cluster.${ZONE_NAME}" \
        "vault-${PREFIX}-cai.apps.${PREFIX}-cai-cluster.${ZONE_NAME}" ;;
    cde)
      printf '%s\n' "console-${PREFIX}-cde.apps.${PREFIX}-cde-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cde-cluster.${ZONE_NAME}" \
        "vault-${PREFIX}-cde.apps.${PREFIX}-cde-cluster.${ZONE_NAME}" ;;
    cdf)
      printf '%s\n' "cdf.console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${ZONE_NAME}" \
        "console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cdf-cluster.${ZONE_NAME}" \
        "vault-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${ZONE_NAME}" ;;
    cdv)
      printf '%s\n' "${PREFIX}-cdv.${PREFIX}-cdv-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cdv-cluster.${ZONE_NAME}" ;;
    cdx)
      printf '%s\n' "${PREFIX}-cdx.${PREFIX}-cdx-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cdx-cluster.${ZONE_NAME}" ;;
    cle)
      printf '%s\n' "${PREFIX}-cle-admin.${PREFIX}-cle-cluster.${ZONE_NAME}" \
        "${PREFIX}-cle.${PREFIX}-cle-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cle-cluster.${ZONE_NAME}" ;;
    cos)
      printf '%s\n' "${PREFIX}-cos-s3.${PREFIX}-cos.${ZONE_NAME}" \
        "knox.${PREFIX}-cos.${ZONE_NAME}" ;;
    csa)
      printf '%s\n' "${PREFIX}-csa-ssb-sse.${PREFIX}-csa-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-csa-cluster.${ZONE_NAME}" ;;
    csm)
      printf '%s\n' "${PREFIX}-csm-kafka-0-broker.${PREFIX}-csm-cluster.${ZONE_NAME}" \
        "${PREFIX}-csm-kafka-1-broker.${PREFIX}-csm-cluster.${ZONE_NAME}" \
        "${PREFIX}-csm-kafka-2-broker.${PREFIX}-csm-cluster.${ZONE_NAME}" \
        "${PREFIX}-csm-kafka.${PREFIX}-csm-cluster.${ZONE_NAME}" \
        "${PREFIX}-csm-surveyor.${PREFIX}-csm-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-csm-cluster.${ZONE_NAME}" ;;
    cwo)
      printf '%s\n' "${PREFIX}-cwo-airflow-api-server.${PREFIX}-cwo-cluster.${ZONE_NAME}" \
        "knox.${PREFIX}-cwo-cluster.${ZONE_NAME}" ;;
  esac
}

target_for() {
  local service="$1" index
  for index in "${!TARGET_SERVICES[@]}"; do
    if [[ "${TARGET_SERVICES[$index]}" == "$service" ]]; then
      printf '%s' "${TARGET_HOSTS[$index]}"
      return 0
    fi
  done
  return 1
}

run_dns() {
  local -a args=(public dns --resource-group "$RESOURCE_GROUP" --zone-name "$ZONE_NAME"
    --prefix "$PREFIX" --endpoint-ip "$ENDPOINT_IP" --ttl "$TTL")
  local fqdn service
  [[ -z "$SUBSCRIPTION" ]] || args+=(--subscription "$SUBSCRIPTION")
  "$DRY_RUN" && args+=(--dry-run)
  "$REPLACE_EXISTING" && args+=(--replace-existing)
  for service in "${SERVICES[@]}"; do
    while IFS= read -r fqdn; do args+=(--fqdn "$fqdn"); done < <(records_for "$service")
  done
  "${SCRIPT_DIR}/sync-azure-records.sh" "${args[@]}"
}

run_caddy() {
  local service fqdn target generation_dir live=false file
  local -a args
  if ! "$DRY_RUN" && [[ "${OUT_DIR%/}" == "${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}" ]]; then
    command -v caddy >/dev/null 2>&1 || die "'caddy' is required for live configuration."
    command -v systemctl >/dev/null 2>&1 || die "'systemctl' is required for live configuration."
    mkdir -p "$OUT_DIR"
    STAGING_DIR="$(mktemp -d "${OUT_DIR%/}/.awc-ds-stage.XXXXXX")"
    BACKUP_DIR="$(mktemp -d "${OUT_DIR%/}/.awc-ds-backup.XXXXXX")"
    generation_dir="$STAGING_DIR"
    live=true
  else
    generation_dir="$OUT_DIR"
  fi
  for service in "${SERVICES[@]}"; do
    target="$(target_for "$service")"
    args=(public caddy --resource-group "$RESOURCE_GROUP" --zone-name "$ZONE_NAME"
      --prefix "$PREFIX" --target "$target" --out-dir "$generation_dir"
      --caddy-file "awc-ds-${service}.caddyfile" --defer-reload)
    "$DRY_RUN" && args+=(--dry-run)
    "$TLS_INSECURE_SKIP_VERIFY" && args+=(--tls-insecure-skip-verify)
    while IFS= read -r fqdn; do args+=(--fqdn "$fqdn"); done < <(records_for "$service")
    "${SCRIPT_DIR}/sync-azure-records.sh" "${args[@]}"
  done

  if "$live"; then
    for service in "${SERVICES[@]}"; do
      file="awc-ds-${service}.caddyfile"
      [[ ! -f "${OUT_DIR%/}/${file}" ]] || cp -p "${OUT_DIR%/}/${file}" "${BACKUP_DIR}/${file}"
    done
    for service in "${SERVICES[@]}"; do
      file="awc-ds-${service}.caddyfile"
      if ! mv "${STAGING_DIR}/${file}" "${OUT_DIR%/}/${file}"; then
        restore_batch
        die "Could not install ${file}; restored the previous AWC snippets."
      fi
    done
    if ! caddy validate --config "$CADDY_MAIN_CONFIG"; then
      restore_batch
      if ! caddy validate --config "$CADDY_MAIN_CONFIG"; then
        die "Caddy validation failed; previous snippets were restored but the prior configuration also failed validation."
      fi
      die "Caddy validation failed; restored the previous AWC snippets."
    fi
    if ! systemctl reload "$CADDY_SERVICE"; then
      restore_batch
      if ! caddy validate --config "$CADDY_MAIN_CONFIG" || ! systemctl reload "$CADDY_SERVICE"; then
        die "Caddy reload failed; previous snippets were restored but service recovery also failed."
      fi
      die "Caddy reload failed; restored the previous AWC snippets and reloaded the prior configuration."
    fi
    rm -rf "$STAGING_DIR" "$BACKUP_DIR"
    STAGING_DIR=""
    BACKUP_DIR=""
  fi
}

restore_batch() {
  local service file
  for service in "${SERVICES[@]}"; do
    file="awc-ds-${service}.caddyfile"
    if [[ -f "${BACKUP_DIR}/${file}" ]]; then
      cp -p "${BACKUP_DIR}/${file}" "${OUT_DIR%/}/${file}" || return 1
    else
      rm -f "${OUT_DIR%/}/${file}" || return 1
    fi
  done
}

main() {
  [[ $# -gt 0 ]] || { usage >&2; exit 1; }
  MODE="$1"
  shift
  [[ "$MODE" == "dns" || "$MODE" == "caddy" || "$MODE" == "all" ]] || die "Mode must be dns, caddy, or all."
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --resource-group) require_value "$@"; RESOURCE_GROUP="$2"; shift 2 ;;
      --zone-name) require_value "$@"; ZONE_NAME="$2"; shift 2 ;;
      --prefix) require_value "$@"; PREFIX="$2"; shift 2 ;;
      --endpoint-ip) require_value "$@"; ENDPOINT_IP="$2"; shift 2 ;;
      --target)
        require_value "$@"
        [[ "$2" == *=* ]] || die "--target must use SERVICE=HOSTNAME."
        service="${2%%=*}"
        host="${2#*=}"
        is_service "$service" || die "Unsupported Data Services target: $service"
        [[ -n "$host" ]] || die "Target for $service is empty."
        target_for "$service" >/dev/null && die "Duplicate target for service: $service"
        TARGET_SERVICES+=("$service")
        TARGET_HOSTS+=("$host")
        shift 2
        ;;
      --ttl) require_value "$@"; TTL="$2"; shift 2 ;;
      --replace-existing) REPLACE_EXISTING=true; shift ;;
      --subscription) require_value "$@"; SUBSCRIPTION="$2"; shift 2 ;;
      --out-dir) require_value "$@"; OUT_DIR="$2"; shift 2 ;;
      --caddy-main-config) require_value "$@"; CADDY_MAIN_CONFIG="$2"; shift 2 ;;
      --caddy-service) require_value "$@"; CADDY_SERVICE="$2"; shift 2 ;;
      --tls-insecure-skip-verify) TLS_INSECURE_SKIP_VERIFY=true; shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done
  [[ -n "$RESOURCE_GROUP" && -n "$ZONE_NAME" && -n "$PREFIX" ]] \
    || die "--resource-group, --zone-name, and --prefix are required."
  [[ "$PREFIX" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || die "Invalid prefix: $PREFIX"
  PREFIX="$(printf '%s' "$PREFIX" | tr 'A-Z' 'a-z')"
  ZONE_NAME="$(printf '%s' "${ZONE_NAME%.}" | tr 'A-Z' 'a-z')"
  [[ "$TTL" =~ ^[1-9][0-9]*$ ]] || die "--ttl must be a positive integer."
  if [[ "$MODE" == "dns" || "$MODE" == "all" ]]; then
    [[ -n "$ENDPOINT_IP" ]] || die "--endpoint-ip is required for $MODE mode."
  fi
  if [[ "$MODE" == "caddy" || "$MODE" == "all" ]]; then
    for service in "${SERVICES[@]}"; do
      target_for "$service" >/dev/null || die "--target ${service}=HOSTNAME is required for $MODE mode."
    done
  fi
  if [[ "$MODE" == "dns" ]]; then
    run_dns
  elif [[ "$MODE" == "caddy" ]]; then
    run_caddy
  else
    run_dns
    run_caddy
  fi
}

main "$@"
