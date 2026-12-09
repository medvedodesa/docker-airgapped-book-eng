#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
STALE_THRESHOLD_HOURS=1
FINDINGS=0

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

echo "=== Replication Status Check ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Get all replication policies
POLICIES=$(harbor_get "replication/policies?page_size=100" | python3 -c "
import json, sys
policies=json.load(sys.stdin)
if isinstance(policies, list):
    for p in policies:
        print(p['id'], p['name'], p.get('enabled', True))
" 2>/dev/null || echo "")

if [ -z "$POLICIES" ]; then
  echo -e "$WARN No replication policies configured"
  exit 0
fi

printf "%-8s %-35s %-12s %-20s %-10s\n" "EXEC_ID" "POLICY" "STATUS" "START_TIME" "DURATION"
printf "%-8s %-35s %-12s %-20s %-10s\n" "-------" "------" "------" "----------" "--------"

NOW_EPOCH=$(date +%s)

while IFS=' ' read -r policy_id policy_name enabled; do
  [ -z "$policy_id" ] && continue

  if [ "$enabled" = "False" ] || [ "$enabled" = "false" ]; then
    echo -e "$WARN Policy $policy_name: DISABLED"
    continue
  fi

  # Get recent executions for this policy
  EXECUTIONS=$(harbor_get "replication/executions?policy_id=$policy_id&page_size=10" | python3 -c "
import json, sys
execs=json.load(sys.stdin)
if isinstance(execs, list):
    for e in execs:
        eid=e.get('id','')
        status=e.get('status','')
        start=e.get('start_time','')
        end=e.get('end_time','')
        succeed=e.get('succeed',0)
        failed=e.get('failed',0)
        print(f'{eid},{status},{start},{end},{succeed},{failed}')
" 2>/dev/null || echo "")

  if [ -z "$EXECUTIONS" ]; then
    echo -e "$WARN Policy $policy_name: no execution history"
    continue
  fi

  FIRST=1
  while IFS=',' read -r exec_id status start_time end_time succeed failed; do
    [ -z "$exec_id" ] && continue

    # Parse start time for staleness check
    START_EPOCH=$(date -d "${start_time%%.*}" +%s 2>/dev/null || \
                  date -j -f "%Y-%m-%dT%H:%M:%S" "${start_time%%.*}" +%s 2>/dev/null || \
                  echo "0")
    DURATION="N/A"
    if [ -n "$end_time" ] && [ "$end_time" != "null" ]; then
      END_EPOCH=$(date -d "${end_time%%.*}" +%s 2>/dev/null || echo "0")
      [ "$END_EPOCH" -gt "$START_EPOCH" ] && \
        DURATION=$(( (END_EPOCH - START_EPOCH) / 60 ))m || DURATION="0m"
    fi

    STATUS_COLOR="$status"
    if [ "$status" = "Failed" ]; then
      STATUS_COLOR="${RED}Failed${NC}"
      [ "$FIRST" = "1" ] && ((FINDINGS++))
    elif [ "$status" = "InProgress" ]; then
      # Running > 1 hour is a concern
      RUNNING_MINS=$(( (NOW_EPOCH - START_EPOCH) / 60 ))
      if [ "$RUNNING_MINS" -gt $(( STALE_THRESHOLD_HOURS * 60 )) ]; then
        STATUS_COLOR="${YELLOW}InProgress(${RUNNING_MINS}m)${NC}"
        [ "$FIRST" = "1" ] && ((FINDINGS++))
      else
        STATUS_COLOR="${YELLOW}InProgress${NC}"
      fi
    elif [ "$status" = "Succeed" ]; then
      STATUS_COLOR="${GREEN}Succeed${NC}"
    fi

    printf "%-8s %-35s " "$exec_id" "${policy_name:0:35}"
    echo -e "${STATUS_COLOR} $(printf '%-20s %-10s' "${start_time:0:19}" "$DURATION")"
    FIRST=0
  done <<< "$EXECUTIONS"
done <<< "$POLICIES"

echo ""
echo "=== Summary ==="
[ "$FINDINGS" -eq 0 ] && echo -e "$PASS All replication jobs healthy" || \
  echo -e "$FAIL $FINDINGS policy/execution issue(s) — check Alertmanager"
exit "$FINDINGS"
