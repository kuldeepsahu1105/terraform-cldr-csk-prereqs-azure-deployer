#!/usr/bin/env bash
set -euo pipefail

if git ls-files | grep -E '(^|/)(terraform\.tfstate($|\.)|terraform\.tfvars($|\.)|.*-csk-prereqs\.json$|.*-cost-assumptions\.txt$)' >/dev/null; then
  echo "Tracked state, secret tfvars, or generated artifact detected." >&2
  exit 1
fi

if grep -RIE \
  --exclude-dir=.git \
  --exclude='*.sample' \
  --exclude='*.md' \
  '(client_secret|robot_secret_key)[[:space:]]*=[[:space:]]*"[^"]+"' \
  .; then
  echo "Possible hard-coded secret detected." >&2
  exit 1
fi

echo "Repository safety checks passed."
