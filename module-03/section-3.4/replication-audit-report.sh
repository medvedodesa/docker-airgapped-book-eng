#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
DAYS="${1:-90}"
REPORT="replication-audit-$(date +%Y%m%d).csv"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

echo "=== ${DAYS}-Day Replication Audit Report ==="
echo "Harbor: $HARBOR_HOST | Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# CSV header
echo "execution_id,policy_id,policy_name,status,start_time,end_time,duration_seconds,succeed_count,failed_count,source,destination" > "$REPORT"

CUTOFF=$(date -d "-${DAYS} days" +%s 2>/dev/null || \
         date -v "-${DAYS}d" +%s 2>/dev/null || \
         echo $(( $(date +%s) - DAYS * 86400 )))

# Get all policies
POLICIES=$(harbor_get "replication/policies?page_size=100" | python3 -c "
import json, sys
policies=json.load(sys.stdin)
if isinstance(policies, list):
    for p in policies:
        src=p.get('src_registry') or {}
        dst=p.get('dest_registry') or {}
        src_url=src.get('url','local') if src else 'local'
        dst_url=dst.get('url','local') if dst else 'local'
        print(f\"{p['id']},{p['name']},{src_url},{dst_url}\")
" 2>/dev/null || echo "")

TOTAL_EXECUTIONS=0
FAILED_EXECUTIONS=0

while IFS=',' read -r policy_id policy_name src_url dst_url; do
  [ -z "$policy_id" ] && continue

  # Get executions, all pages
  PAGE=1
  while true; do
    EXECS=$(harbor_get "replication/executions?policy_id=$policy_id&page_size=100&page=$PAGE" | \
      python3 -c "
import json, sys
execs=json.load(sys.stdin)
if not isinstance(execs, list) or not execs:
    sys.exit(1)
for e in execs:
    print(e.get('id',''), e.get('status',''), e.get('start_time',''),
          e.get('end_time',''), e.get('succeed',0), e.get('failed',0), sep=',')
" 2>/dev/null || break)

    [ -z "$EXECS" ] && break

    while IFS=',' read -r exec_id status start_time end_time succeed failed; do
      [ -z "$exec_id" ] && continue

      START_EPOCH=$(date -d "${start_time%%.*}" +%s 2>/dev/null || echo "0")
      [ "$START_EPOCH" -lt "$CUTOFF" ] && continue

      END_EPOCH=$(date -d "${end_time%%.*}" +%s 2>/dev/null || echo "0")
      DURATION=$(( END_EPOCH > START_EPOCH ? END_EPOCH - START_EPOCH : 0 ))

      echo "$exec_id,$policy_id,$policy_name,$status,${start_time:0:19},${end_time:0:19},$DURATION,$succeed,$failed,$src_url,$dst_url" >> "$REPORT"
      ((TOTAL_EXECUTIONS++))
      [ "$status" = "Failed" ] && ((FAILED_EXECUTIONS++))
    done <<< "$EXECS"

    ((PAGE++))
    # Check if we got a full page; if less than 100, done
    EXEC_COUNT=$(echo "$EXECS" | wc -l)
    [ "$EXEC_COUNT" -lt 100 ] && break
  done
done <<< "$POLICIES"

echo ""
echo "Report: $REPORT"
echo "Total executions (${DAYS}d): $TOTAL_EXECUTIONS"
echo "Failed: $FAILED_EXECUTIONS"
[ "$FAILED_EXECUTIONS" -gt 0 ] && \
  echo -e "${RED}[WARN]${NC} Failed replication executions in period — review report"
echo ""
echo "Columns: execution_id, policy_id, policy_name, status, start_time, end_time, duration_s, succeed, failed, source, destination"
