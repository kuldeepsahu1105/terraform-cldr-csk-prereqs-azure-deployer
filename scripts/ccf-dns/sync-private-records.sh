#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -ge 1 ]] || exec "${SCRIPT_DIR}/sync-azure-records.sh" private dns --help
exec "${SCRIPT_DIR}/sync-azure-records.sh" private "$@"
