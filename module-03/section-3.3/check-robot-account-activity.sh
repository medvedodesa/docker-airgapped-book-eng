#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
WARN_DAYS=14
MAX_DAYS=90
FINDINGS=0

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

NOW_EPOCH=$(date +%s)

echo "=== Robot Account Activity and Expiration Check ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Policy: max ${MAX_DAYS} days, warn at ${WARN_DAYS} days"
echo ""

ROBOTS=$(harbor_get "robots?page_size=100&level=system" 2>/dev/null || echo "[]")

printf "%-35s %-15s %-12s %-10s\n" "ROBOT_ACCOUNT" "EXPIRES" "DAYS_LEFT" "STATUS"
printf "%-35s %-15s %-12s %-10s\n" "------------" "-------" "---------" "------"

echo "$ROBOTS" | python3 -c "
import json, sys, datetime

robots = json.load(sys.stdin)
if not isinstance(robots, list):
    sys.exit(0)
for r in robots:
    name = r.get('name', '')
    expiry = r.get('expires_at', -1)
    disabled = r.get('disable', False)
    print(f'{name},{expiry},{disabled}')
" 2>/dev/null | while IFS=',' read -r name expiry_epoch disabled; do
  [ -z "$name" ] && continue

  if [ "$expiry_epoch" = "-1" ] || [ "$expiry_epoch" = "0" ]; then
    echo -e "$FAIL $name: PERMANENT (never expires) — violates C-3.3-2"
    printf "%-35s %-15s %-12s %-10s\n" "$name" "NEVER" "∞" "PERMANENT"
    ((FINDINGS++))
    continue
  fi

  DAYS_LEFT=$(( (expiry_epoch - NOW_EPOCH) / 86400 ))
  EXPIRY_DATE=$(date -d "@$expiry_epoch" +%Y-%m-%d 2>/dev/null || \
                date -r "$expiry_epoch" +%Y-%m-%d 2>/dev/null || echo "unknown")

  if [ "$disabled" = "True" ] || [ "$disabled" = "true" ]; then
    printf "%-35s %-15s %-12s %-10s\n" "$name" "$EXPIRY_DATE" "$DAYS_LEFT" "DISABLED"
    continue
  fi

  if [ "$DAYS_LEFT" -lt 0 ]; then
    echo -e "$FAIL $name: EXPIRED ${EXPIRY_DATE} — revoke immediately"
    printf "%-35s %-15s %-12s %-10s\n" "$name" "$EXPIRY_DATE" "EXPIRED" "EXPIRED"
    ((FINDINGS++))
  elif [ "$DAYS_LEFT" -le "$WARN_DAYS" ]; then
    echo -e "$WARN $name: expires in $DAYS_LEFT days ($EXPIRY_DATE)"
    printf "%-35s %-15s %-12s %-10s\n" "$name" "$EXPIRY_DATE" "$DAYS_LEFT" "EXPIRING"
  elif [ "$DAYS_LEFT" -gt "$MAX_DAYS" ]; then
    echo -e "$WARN $name: TTL exceeds ${MAX_DAYS}d policy (${DAYS_LEFT}d remaining)"
    printf "%-35s %-15s %-12s %-10s\n" "$name" "$EXPIRY_DATE" "$DAYS_LEFT" "TTL_HIGH"
    ((FINDINGS++))
  else
    printf "%-35s %-15s %-12s %-10s\n" "$name" "$EXPIRY_DATE" "$DAYS_LEFT" "OK"
  fi
done

echo ""
echo "=== Summary ==="
echo "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
