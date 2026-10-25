#!/usr/bin/env bash
set -euo pipefail

if git ls-files \
  | grep -E '(^|/)(terraform\.tfstate($|\.)|terraform\.tfvars($|\.)|.*-csk-prereqs\.json$|.*-cost-assumptions\.txt$|.*-azure-credentials\.json$|.*-cost-report\.(txt|json|csv)$)|^artifacts/costs/' \
  | grep -vE '(^|/)terraform\.tfvars\.sample$' >/dev/null; then
  echo "Tracked state, secret tfvars, or generated artifact detected." >&2
  exit 1
fi

for artifact in safety-test-cost-report.txt safety-test-cost-report.json safety-test-cost-report.csv artifacts/costs/terraform-show.json; do
  if ! git check-ignore -q "$artifact"; then
    echo "Cost artifact filename pattern is not gitignored: $artifact" >&2
    exit 1
  fi
done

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
