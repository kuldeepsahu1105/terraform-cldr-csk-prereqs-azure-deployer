#!/usr/bin/env bash
set -euo pipefail

ZONE_ID=""
ZONE_NAME=""
PREFIX=""
ENDPOINT_IP=""
TTL=300
REGION="${AWS_REGION:-us-east-1}"
DRY_RUN=false
REPLACE_EXISTING=false
RECORD_LABELS=()
RECORD_FQDNS=()
RECORD_NAMES=()
RECORD_ACTIONS=()
DEFAULT_RECORD_LABELS=(app api hub grafana prometheus eks-proxy tekton agent storybook)

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
require_value() { [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."; }

usage() {
  cat <<'EOF'
Synchronize CCF A records in one explicit Route 53 hosted zone.

Usage:
  sync-route53-records.sh --zone-id ID --zone-name DOMAIN --endpoint-ip IPv4 [options]

Required:
  --zone-id ID         Exact Route 53 hosted zone ID (no discovery is performed)
  --zone-name DOMAIN   Exact zone name
  --endpoint-ip IPv4   A-record address

Options:
  --prefix LABEL       Prefix used with default or --record names
  --record LABEL       Service label; repeat to replace the CCF defaults
  --fqdn DOMAIN        Full record name; repeat for nested/AWC names
  --ttl SECONDS        A-record TTL (default: 300)
  --replace-existing   Replace an existing A record set with the requested IP
  --region REGION      AWS CLI signing region (default: us-east-1)
  --dry-run            Preview without writing Route 53
  -h, --help           Show this help

Authentication is read from the AWS CLI credential chain. Do not pass keys as
arguments or store them in Terraform configuration, user data, or this repo.
EOF
}

normalize_domain() {
  printf '%s' "${1%.}" | LC_ALL=C tr 'A-Z' 'a-z'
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
  local label
  for label in "${RECORD_LABELS[@]}"; do
    append_record_name "${label}.${PREFIX}.${ZONE_NAME}"
  done
  for label in "${RECORD_FQDNS[@]}"; do
    append_record_name "$label"
  done
}

read_existing_record() {
  local fqdn="$1" response
  response="$(aws route53 list-resource-record-sets \
    --hosted-zone-id "$ZONE_ID" \
    --start-record-name "${fqdn}." \
    --start-record-type A \
    --max-items 1 \
    --region "$REGION" \
    --output json)"
  jq -c --arg name "${fqdn}." '
    [.ResourceRecordSets[]?
      | select((.Name | ascii_downcase) == ($name | ascii_downcase) and .Type == "A")]
    | .[0] // null
  ' <<< "$response"
}

record_matches_target() {
  jq -e --arg endpoint "$ENDPOINT_IP" --argjson ttl "$TTL" '
    . != null and
    .AliasTarget == null and
    .TTL == $ttl and
    [.ResourceRecords[]?.Value] == [$endpoint]
  ' <<< "$1" >/dev/null
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --zone-id) require_value "$@"; ZONE_ID="$2"; shift 2 ;;
      --zone-name) require_value "$@"; ZONE_NAME="$2"; shift 2 ;;
      --endpoint-ip) require_value "$@"; ENDPOINT_IP="$2"; shift 2 ;;
      --prefix) require_value "$@"; PREFIX="$2"; shift 2 ;;
      --record) require_value "$@"; RECORD_LABELS+=("$2"); shift 2 ;;
      --fqdn) require_value "$@"; RECORD_FQDNS+=("$(normalize_domain "$2")"); shift 2 ;;
      --ttl) require_value "$@"; TTL="$2"; shift 2 ;;
      --replace-existing) REPLACE_EXISTING=true; shift ;;
      --region) require_value "$@"; REGION="$2"; shift 2 ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done

  [[ -n "$ZONE_ID" ]] || die "--zone-id is required."
  [[ "$ZONE_ID" =~ ^Z[A-Z0-9]+$ ]] || die "--zone-id must be a Route 53 hosted zone ID."
  [[ -n "$ZONE_NAME" ]] || die "--zone-name is required."
  ZONE_NAME="$(normalize_domain "$ZONE_NAME")"
  validate_domain "$ZONE_NAME"
  [[ -n "$ENDPOINT_IP" ]] || die "--endpoint-ip is required."
  validate_ipv4 "$ENDPOINT_IP"
  [[ "$TTL" =~ ^[1-9][0-9]*$ ]] || die "--ttl must be a positive integer."
  [[ -n "$REGION" ]] || die "--region must not be empty."
  command -v aws >/dev/null 2>&1 || die "'aws' (AWS CLI v2) is required."
  command -v jq >/dev/null 2>&1 || die "'jq' is required."
  if [[ -n "${AWS_ACCESS_KEY_ID:-}" && -z "${AWS_SECRET_ACCESS_KEY:-}" ]] ||
    [[ -z "${AWS_ACCESS_KEY_ID:-}" && -n "${AWS_SECRET_ACCESS_KEY:-}" ]]; then
    die "Set both AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY, or use another AWS CLI credential source."
  fi
  local aws_version
  aws_version="$(aws --version 2>&1)" || die "Unable to run AWS CLI."
  [[ "$aws_version" == aws-cli/2.* ]] || die "AWS CLI v2 is required."

  PREFIX="$(normalize_domain "$PREFIX")"
  if [[ ${#RECORD_LABELS[@]} -gt 0 || ${#RECORD_FQDNS[@]} -eq 0 ]]; then
    [[ -n "$PREFIX" ]] || die "--prefix is required with --record or the default record list."
    validate_label "$PREFIX"
  fi
  if [[ ${#RECORD_LABELS[@]} -eq 0 && ${#RECORD_FQDNS[@]} -eq 0 ]]; then
    RECORD_LABELS=("${DEFAULT_RECORD_LABELS[@]}")
  fi
  local label
  for label in "${RECORD_LABELS[@]}"; do validate_label "$label"; done
  build_record_names

  local index fqdn existing action
  for index in "${!RECORD_NAMES[@]}"; do
    fqdn="${RECORD_NAMES[$index]}"
    existing="$(read_existing_record "$fqdn")"
    if [[ "$existing" == "null" ]]; then
      action="CREATE"
    elif record_matches_target "$existing"; then
      action="SKIP"
    else
      if ! "$REPLACE_EXISTING"; then
        die "${fqdn} has a different A record set; no changes were applied. Review --dry-run and pass --replace-existing to replace it."
      fi
      action="UPSERT"
    fi
    RECORD_ACTIONS+=("$action")
  done

  local changes="[]" change batch response change_id
  for index in "${!RECORD_NAMES[@]}"; do
    action="${RECORD_ACTIONS[$index]}"
    fqdn="${RECORD_NAMES[$index]}"
    if [[ "$action" == "SKIP" ]]; then
      log "[SKIP] ${fqdn} already A ${ENDPOINT_IP} TTL ${TTL}"
      continue
    fi
    log "[${action}] ${fqdn} -> A ${ENDPOINT_IP} TTL ${TTL}"
    change="$(jq -cn \
      --arg action "$action" \
      --arg name "${fqdn}." \
      --arg ip "$ENDPOINT_IP" \
      --argjson ttl "$TTL" \
      '{Action:$action,ResourceRecordSet:{Name:$name,Type:"A",TTL:$ttl,ResourceRecords:[{Value:$ip}]}}')"
    changes="$(jq -cn --argjson changes "$changes" --argjson change "$change" '$changes + [$change]')"
  done

  if "$DRY_RUN"; then
    printf '\nRoute 53 summary (dry-run; no changes applied)\n'
  else
    if [[ "$(jq 'length' <<< "$changes")" -gt 0 ]]; then
      batch="$(jq -cn --argjson changes "$changes" '{Comment:"Managed by sync-route53-records.sh",Changes:$changes}')"
      response="$(aws route53 change-resource-record-sets \
        --hosted-zone-id "$ZONE_ID" \
        --change-batch "$batch" \
        --region "$REGION" \
        --output json)"
      change_id="$(jq -r '.ChangeInfo.Id // empty' <<< "$response")"
      [[ -n "$change_id" ]] || die "Route 53 did not return a change ID."
      change_id="${change_id##*/}"
      aws route53 wait resource-record-sets-changed --id "$change_id" --region "$REGION"
      log "Route 53 change ${change_id} is synchronized."
    else
      log "All requested A records already match; nothing to change."
    fi
    printf '\nRoute 53 summary\n'
  fi

  printf 'Hosted zone: %s (%s)\nTarget: A -> %s TTL %s\n' "$ZONE_NAME" "$ZONE_ID" "$ENDPOINT_IP" "$TTL"
  for index in "${!RECORD_NAMES[@]}"; do
    printf '  %s  %s\n' "${RECORD_NAMES[$index]}" "${RECORD_ACTIONS[$index]}"
  done
}

main "$@"
