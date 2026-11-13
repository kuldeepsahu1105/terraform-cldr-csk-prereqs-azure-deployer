#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -gt 0 ]] || { printf 'Usage: sync-awc-core.sh <dns|caddy|all> [options]\n' >&2; exit 1; }
MODE="$1"
shift
case "$MODE" in
  -h|--help) exec "${SCRIPT_DIR}/sync-azure-records.sh" public dns --help ;;
  dns|caddy|all) ;;
  *) printf 'ERROR: mode must be dns, caddy, or all.\n' >&2; exit 1 ;;
esac

exec "${SCRIPT_DIR}/sync-azure-records.sh" public "$MODE" "$@" \
  --record console \
  --record knox \
  --record registry \
  --caddy-file awc.caddyfile
