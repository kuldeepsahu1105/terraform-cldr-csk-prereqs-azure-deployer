#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/ccf-dns/sync-route53-records.sh"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

mkdir -p "$TMP_DIR/bin"
cat > "$TMP_DIR/bin/aws" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "--version" ]]; then
  echo "aws-cli/2.17.0 Python/3.12"
  exit 0
fi
printf '%s\n' "$*" >> "$AWS_CALLS"

if [[ "$1 $2" == "route53 list-resource-record-sets" ]]; then
  record_name=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "--start-record-name" ]]; then
      record_name="$2"
      break
    fi
    shift
  done
  case "${AWS_FAKE_STATE:-empty}" in
    empty) printf '{"ResourceRecordSets":[]}\n' ;;
    matching|conflict)
      ip="$AWS_FAKE_IP"
      [[ "$AWS_FAKE_STATE" != conflict ]] || ip="192.0.2.99"
      jq -cn --arg name "$record_name" --arg ip "$ip" \
        '{"ResourceRecordSets":[{"Name":$name,"Type":"A","TTL":300,"ResourceRecords":[{"Value":$ip}]}]}'
      ;;
    *) echo "Unexpected fake state" >&2; exit 2 ;;
  esac
  exit 0
fi

if [[ "$1 $2" == "route53 change-resource-record-sets" ]]; then
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "--change-batch" ]]; then
      printf '%s\n' "$2" > "$AWS_CHANGE_BATCH"
      break
    fi
    shift
  done
  printf '{"ChangeInfo":{"Id":"/change/C123"}}\n'
  exit 0
fi

if [[ "$1 $2 $3" == "route53 wait resource-record-sets-changed" ]]; then
  exit 0
fi

echo "Unexpected AWS CLI invocation: $*" >&2
exit 2
EOF
chmod +x "$TMP_DIR/bin/aws"

export PATH="$TMP_DIR/bin:$PATH"
export AWS_CALLS="$TMP_DIR/aws-calls"
export AWS_CHANGE_BATCH="$TMP_DIR/change-batch.json"
export AWS_FAKE_IP="192.0.2.10"

run_script() {
  : > "$AWS_CALLS"
  rm -f "$AWS_CHANGE_BATCH"
  bash "$SCRIPT" --zone-id Z0123456789EXAMPLE --zone-name example.com \
    --endpoint-ip "$AWS_FAKE_IP" "$@"
}

bash -n "$SCRIPT"

dry_run_output="$(run_script --fqdn app.example.com --fqdn api.example.com --dry-run)"
grep -q "dry-run; no changes applied" <<< "$dry_run_output"
[[ "$(grep -c 'list-resource-record-sets' "$AWS_CALLS")" -eq 2 ]]
! grep -q 'change-resource-record-sets' "$AWS_CALLS"

run_script --fqdn app.example.com --fqdn api.example.com >/dev/null
jq -e '
  (.Changes | length) == 2 and
  all(.Changes[]; .Action == "CREATE" and
    .ResourceRecordSet.Type == "A" and
    .ResourceRecordSet.ResourceRecords[0].Value == "192.0.2.10")
' "$AWS_CHANGE_BATCH" >/dev/null
grep -q 'resource-record-sets-changed --id C123' "$AWS_CALLS"

export AWS_FAKE_STATE=matching
matching_output="$(run_script --fqdn app.example.com)"
grep -q 'All requested A records already match' <<< "$matching_output"
! grep -q 'change-resource-record-sets' "$AWS_CALLS"

export AWS_FAKE_STATE=conflict
if run_script --fqdn app.example.com >"$TMP_DIR/conflict.out" 2>"$TMP_DIR/conflict.err"; then
  echo "Expected existing-record conflict to fail." >&2
  exit 1
fi
grep -q 'no changes were applied' "$TMP_DIR/conflict.err"
! grep -q 'change-resource-record-sets' "$AWS_CALLS"

run_script --fqdn app.example.com --replace-existing >/dev/null
jq -e '
  (.Changes | length) == 1 and
  .Changes[0].Action == "UPSERT" and
  .Changes[0].ResourceRecordSet.Type == "A"
' "$AWS_CHANGE_BATCH" >/dev/null

export AWS_FAKE_STATE=empty
if run_script --fqdn outside.other.com >"$TMP_DIR/invalid.out" 2>"$TMP_DIR/invalid.err"; then
  echo "Expected out-of-zone record name to fail." >&2
  exit 1
fi
grep -q 'outside zone example.com' "$TMP_DIR/invalid.err"
[[ ! -s "$AWS_CALLS" ]]

if AWS_ACCESS_KEY_ID=test-key AWS_SECRET_ACCESS_KEY= run_script \
  --fqdn app.example.com >"$TMP_DIR/credentials.out" 2>"$TMP_DIR/credentials.err"; then
  echo "Expected incomplete AWS key pair to fail." >&2
  exit 1
fi
grep -q 'Set both AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY' "$TMP_DIR/credentials.err"
[[ ! -s "$AWS_CALLS" ]]

echo "Route 53 DNS script tests passed."
