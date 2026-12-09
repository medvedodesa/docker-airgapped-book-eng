#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
WARN_THRESHOLD=80
ALERT_THRESHOLD=90

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
API="https://$HARBOR_HOST/api/v2.0"
CURL="curl -sk --max-time 15 $AUTH"

echo "=== Harbor Storage Report ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# System info from Harbor API
SYSINFO=$($CURL "$API/systeminfo" 2>/dev/null || echo "{}")

TOTAL_KB=$(echo "$SYSINFO" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('total_capacity', 0))
" 2>/dev/null || echo "0")

FREE_KB=$(echo "$SYSINFO" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('free_space', 0))
" 2>/dev/null || echo "0")

if [ "$TOTAL_KB" -gt 0 ]; then
  USED_KB=$(( TOTAL_KB - FREE_KB ))
  TOTAL_GB=$(( TOTAL_KB / 1024 / 1024 ))
  USED_GB=$(( USED_KB / 1024 / 1024 ))
  FREE_GB=$(( FREE_KB / 1024 / 1024 ))
  PCT=$(( USED_KB * 100 / TOTAL_KB ))

  echo "--- Blob Storage ---"
  echo "Total:  ${TOTAL_GB} GB"
  echo "Used:   ${USED_GB} GB  (${PCT}%)"
  echo "Free:   ${FREE_GB} GB"
  echo ""

  # Threshold check
  if [ "$PCT" -ge "$ALERT_THRESHOLD" ]; then
    echo -e "${RED}[ALERT]${NC} Storage utilization ${PCT}% ≥ ${ALERT_THRESHOLD}% — CRITICAL"
    echo "         Immediate action required: run GC or expand storage"
  elif [ "$PCT" -ge "$WARN_THRESHOLD" ]; then
    echo -e "${YELLOW}[WARN]${NC}  Storage utilization ${PCT}% ≥ ${WARN_THRESHOLD}% — plan expansion"
  else
    echo -e "${GREEN}[PASS]${NC}  Storage utilization ${PCT}% — within normal range"
  fi
else
  echo -e "${YELLOW}[WARN]${NC} Cannot get storage info from Harbor API"
fi

# Per-project storage breakdown
echo ""
echo "--- Per-Project Storage ---"
PROJECTS=$($CURL "$API/projects?page_size=100" 2>/dev/null | python3 -c "
import json, sys
projects=json.load(sys.stdin)
for p in projects:
    repos=p.get('repo_count',0)
    name=p.get('name','')
    print(f'{name},{repos}')
" 2>/dev/null || echo "")

printf "%-30s %10s\n" "PROJECT" "REPOS"
printf "%-30s %10s\n" "-------" "-----"
while IFS=',' read -r name repos; do
  [ -z "$name" ] && continue
  printf "%-30s %10s\n" "$name" "$repos"
done <<< "$PROJECTS"

# Disk check (if running locally)
echo ""
echo "--- Host Filesystem ---"
for dir in /data/registry /data/harbor /var/data/registry; do
  if [ -d "$dir" ]; then
    df -h "$dir" | awk 'NR==2 {printf "%-30s used=%-8s free=%-8s use%%=%s\n", $6, $3, $4, $5}'
  fi
done

echo ""
echo "Run harbor-health-check.sh for full component status."
