#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'

VAULT_AUDIT_LOG="${VAULT_AUDIT_LOG:-/var/log/vault/audit.log}"
DAYS="${1:-7}"
FILTER_PATH="${2:-}"
REPORT="vault-secret-access-$(date +%Y%m%d).csv"

echo "=== Vault Secret Access Audit ==="
echo "Audit log: $VAULT_AUDIT_LOG"
echo "Period: last $DAYS days"
[ -n "$FILTER_PATH" ] && echo "Filter: $FILTER_PATH"
echo ""

[ ! -f "$VAULT_AUDIT_LOG" ] && {
  echo -e "${RED}[ERROR]${NC} Audit log not found: $VAULT_AUDIT_LOG"
  echo "Enable audit: vault audit enable file file_path=$VAULT_AUDIT_LOG"
  exit 1
}

CUTOFF=$(date -d "-${DAYS} days" +%s 2>/dev/null || \
         date -v "-${DAYS}d" +%s 2>/dev/null || \
         echo $(( $(date +%s) - DAYS * 86400 )))

echo "timestamp,operation,path,accessor,client_token_accessor,remote_addr,status" > "$REPORT"

python3 << PYEOF
import json, sys, datetime

cutoff = $CUTOFF
filter_path = "$FILTER_PATH"
report_file = "$REPORT"
audit_log = "$VAULT_AUDIT_LOG"

access_counts = {}
with open(audit_log) as f, open(report_file, 'a') as out:
    for line in f:
        line = line.strip()
        if not line:
            continue
        try:
            entry = json.loads(line)
        except:
            continue

        if entry.get('type') != 'request':
            continue

        req = entry.get('request', {})
        auth = entry.get('auth', {})
        ts_str = entry.get('time', '')

        # Parse timestamp
        try:
            ts = datetime.datetime.fromisoformat(ts_str.replace('Z', '+00:00'))
            ts_epoch = int(ts.timestamp())
        except:
            continue

        if ts_epoch < cutoff:
            continue

        path = req.get('path', '')
        operation = req.get('operation', '')
        accessor = auth.get('accessor', '')
        display_name = auth.get('display_name', 'unknown')
        remote = entry.get('request', {}).get('remote_address', '')

        if filter_path and filter_path not in path:
            continue

        # Skip non-secret paths
        if not any(p in path for p in ['secret/', 'pki', 'database/', 'kv/']):
            continue

        status = 'success' if not entry.get('error') else 'error'
        out.write(f'{ts_str},{operation},{path},{display_name},{accessor},{remote},{status}\n')

        key = f'{display_name}:{path}'
        access_counts[key] = access_counts.get(key, 0) + 1

print('Top 20 secret access patterns:')
for k, v in sorted(access_counts.items(), key=lambda x: -x[1])[:20]:
    user, path = k.split(':', 1)
    print(f'  {v:4d}x  {user:30s}  {path}')
PYEOF

echo ""
echo "Report: $REPORT"
echo "For detailed analysis: grep 'ERROR\\|error' $VAULT_AUDIT_LOG | python3 -m json.tool | grep -A5 'path'"
