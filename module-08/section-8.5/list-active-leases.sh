#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
WARN="${YELLOW}[WARN]${NC}"

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
PREFIX="${1:-}"  # optional path prefix, e.g. "database/" or "ssh/"
WARN_EXPIRE_MINS="${WARN_EXPIRE_MINS:-60}"

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Active Vault Leases ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
[ -n "$PREFIX" ] && echo "Prefix: $PREFIX"
echo ""

# List leases (requires sys/leases/lookup permissions)
LIST_PATH="${PREFIX:-sys/leases/lookup}"

LEASES=$(vault list -format=json "sys/leases/lookup/${PREFIX}" 2>/dev/null || echo "[]")

if echo "$LEASES" | grep -q '"errors"'; then
  echo -e "${RED}[ERROR]${NC} Cannot list leases — verify token has sys/leases/lookup permissions"
  exit 1
fi

LEASE_IDS=$(echo "$LEASES" | python3 -c "
import json,sys
ids=json.load(sys.stdin)
for lid in (ids if isinstance(ids,list) else []):
    print(lid)
" 2>/dev/null || echo "")

if [ -z "$LEASE_IDS" ]; then
  echo "No active leases found for path: ${PREFIX:-/}"
  exit 0
fi

printf "%-50s %-20s %-10s %-s\n" "LEASE_ID" "EXPIRY" "RENEWABLE" "STATUS"
printf "%-50s %-20s %-10s %-s\n" "--------" "------" "---------" "------"

NOW=$(date +%s)
EXPIRING_SOON=0

while IFS= read -r lease_id; do
  [ -z "$lease_id" ] && continue

  LEASE_INFO=$(vault lease lookup "$lease_id" -format=json 2>/dev/null || echo "{}")
  EXPIRE_TIME=$(echo "$LEASE_INFO" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('expire_time',''))
" 2>/dev/null || echo "")
  RENEWABLE=$(echo "$LEASE_INFO" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('renewable',False))
" 2>/dev/null || echo "false")

  STATUS="active"
  if [ -n "$EXPIRE_TIME" ]; then
    EXP_EPOCH=$(date -d "$EXPIRE_TIME" +%s 2>/dev/null || echo "0")
    MINS_LEFT=$(( (EXP_EPOCH - NOW) / 60 ))
    if [ "$EXP_EPOCH" -lt "$NOW" ]; then
      STATUS="EXPIRED"
    elif [ "$MINS_LEFT" -lt "$WARN_EXPIRE_MINS" ]; then
      STATUS="EXPIRING_${MINS_LEFT}m"
      ((EXPIRING_SOON++))
    fi
    EXPIRE_DISPLAY="${EXPIRE_TIME:0:19}"
  else
    EXPIRE_DISPLAY="unknown"
  fi

  printf "%-50s %-20s %-10s %-s\n" \
    "${lease_id:0:50}" "$EXPIRE_DISPLAY" "$RENEWABLE" "$STATUS"
done <<< "$LEASE_IDS"

echo ""
TOTAL=$(echo "$LEASE_IDS" | wc -l)
echo "Total: $TOTAL | Expiring within ${WARN_EXPIRE_MINS}min: $EXPIRING_SOON"
[ "$EXPIRING_SOON" -gt 0 ] && \
  echo -e "$WARN $EXPIRING_SOON lease(s) expiring soon — renew or consumers will lose access"
