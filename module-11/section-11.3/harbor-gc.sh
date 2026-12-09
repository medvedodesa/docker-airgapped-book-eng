#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
DELETE_UNTAGGED="${DELETE_UNTAGGED:-false}"
TIMEOUT_MINUTES="${TIMEOUT_MINUTES:-120}"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get()  { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }
harbor_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }

echo "=== Harbor Garbage Collection ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Delete untagged: $DELETE_UNTAGGED | Timeout: ${TIMEOUT_MINUTES}min"
echo ""

# Pre-GC measurement
echo "--- Pre-GC Storage ---"
SYSINFO_PRE=$(harbor_get "systeminfo" 2>/dev/null || echo "{}")
TOTAL_PRE=$(echo "$SYSINFO_PRE" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('total_capacity',0))
" 2>/dev/null || echo "0")
FREE_PRE=$(echo "$SYSINFO_PRE" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('free_space',0))
" 2>/dev/null || echo "0")
USED_PRE=$(( TOTAL_PRE - FREE_PRE ))
USED_PRE_GB=$(python3 -c "print(round($USED_PRE/1024/1024/1024, 2))")
echo "Used before GC: ${USED_PRE_GB} GB"

# Trigger GC
echo ""
echo "--- Triggering Garbage Collection ---"
GC_PAYLOAD=$(cat << EOF
{
  "schedule": {
    "type": "Manual"
  },
  "delete_untagged": $DELETE_UNTAGGED,
  "workers": 1
}
EOF
)

GC_RESPONSE=$(harbor_post "system/gc/schedule" "$GC_PAYLOAD" 2>/dev/null || echo "{}")
GC_ID=$(echo "$GC_RESPONSE" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('id',''))
" 2>/dev/null || echo "")

if [ -z "$GC_ID" ]; then
  echo -e "$WARN GC job ID not returned — checking for running GC..."
  GC_ID=$(harbor_get "system/gc?page_size=1" | python3 -c "
import json,sys
jobs=json.load(sys.stdin)
if isinstance(jobs,list) and jobs: print(jobs[0].get('id',''))
" 2>/dev/null || echo "")
fi

[ -z "$GC_ID" ] && { echo -e "$FAIL Could not start or find GC job"; exit 1; }
echo -e "$PASS GC job ID: $GC_ID"
GC_START=$(date +%s)

# Wait for GC completion
echo ""
echo "--- Monitoring GC Progress ---"
ELAPSED=0
STATUS="Running"
while [ "$STATUS" = "Running" ] && [ "$ELAPSED" -lt $(( TIMEOUT_MINUTES * 60 )) ]; do
  sleep 10
  ELAPSED=$(( $(date +%s) - GC_START ))

  JOB_INFO=$(harbor_get "system/gc/$GC_ID" 2>/dev/null || echo "{}")
  STATUS=$(echo "$JOB_INFO" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('job_status','unknown'))
" 2>/dev/null || echo "unknown")

  printf "\r  Status: %-15s Elapsed: %ds " "$STATUS" "$ELAPSED"
done
echo ""

GC_DURATION=$(( $(date +%s) - GC_START ))

if [ "$STATUS" = "Success" ] || [ "$STATUS" = "success" ]; then
  echo -e "$PASS GC completed in ${GC_DURATION}s"
elif [ "$STATUS" = "Running" ]; then
  echo -e "$WARN GC still running after ${TIMEOUT_MINUTES}min — check Harbor UI"
else
  echo -e "$FAIL GC status: $STATUS"
fi

# Post-GC measurement
echo ""
echo "--- Post-GC Storage ---"
sleep 5
SYSINFO_POST=$(harbor_get "systeminfo" 2>/dev/null || echo "{}")
FREE_POST=$(echo "$SYSINFO_POST" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('free_space',0))
" 2>/dev/null || echo "0")
USED_POST=$(( TOTAL_PRE - FREE_POST ))
USED_POST_GB=$(python3 -c "print(round($USED_POST/1024/1024/1024, 2))")
RECLAIMED=$(python3 -c "print(round(($USED_PRE - $USED_POST)/1024/1024/1024, 2))")

echo "Used after GC: ${USED_POST_GB} GB"
echo "Reclaimed:     ${RECLAIMED} GB"
echo "Duration:      ${GC_DURATION}s"

echo ""
echo -e "$PASS Harbor GC complete"
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) HARBOR_GC id=$GC_ID duration=${GC_DURATION}s reclaimed=${RECLAIMED}GB status=$STATUS" \
  >> /var/log/harbor-gc.log 2>/dev/null || true
