#!/usr/bin/env bash
set -euo pipefail

if git ls-files \
  | grep -E '(^|/)(terraform\.tfstate($|\.)|terraform\.tfvars($|\.)|.*-csk-prereqs\.json$|.*-cost-assumptions\.txt$|.*-cost-report-v1\.(json|txt|csv)$|.*-azure-credentials\.json$|.*-azure-bastion-ssh-key\.pem$|cost-inputs/)' \
  | grep -vE '(^|/)terraform\.tfvars\.sample$' >/dev/null; then
  echo "Tracked state, secret tfvars, or generated artifact detected." >&2
  exit 1
fi

if ! git check-ignore -q "safety-test-azure-bastion-ssh-key.pem"; then
  echo "Generated SSH private key filename pattern is not gitignored." >&2
  exit 1
fi

if ! git check-ignore -q "safety-test-azure-credentials.json"; then
  echo "Azure credential bundle filename pattern is not gitignored." >&2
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
