#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
STALE_PULL_DAYS="${STALE_PULL_DAYS:-90}"
SCAN_STALE_DAYS="${SCAN_STALE_DAYS:-7}"
REPORT="harbor-maintenance-$(date +%Y%m%d).txt"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

log() { echo -e "$1" | tee -a "$REPORT"; }

{
  echo "=== Harbor Biweekly Maintenance Report ==="
  echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
} | tee "$REPORT"

log ""
NOW_EPOCH=$(date +%s)

# Section 1: Images with stale scan results
log "--- 1. Images with Stale Scan Results ---"
STALE_SCAN_COUNT=0
TRIVY_DB_AGE_DAYS=$(( SCAN_STALE_DAYS ))  # Assume DB updated within this window

PROJECTS=$(harbor_get "projects?page_size=100" | python3 -c "
import json,sys; [print(p['name']) for p in json.load(sys.stdin)]
" 2>/dev/null || echo "")

while IFS= read -r project; do
  [ -z "$project" ] && continue
  REPOS=$(harbor_get "projects/$project/repositories?page_size=100" | python3 -c "
import json,sys
for r in json.load(sys.stdin): print(r['name'])
" 2>/dev/null || echo "")

  while IFS= read -r repo; do
    [ -z "$repo" ] && continue
    ARTIFACTS=$(harbor_get "projects/$project/repositories/${repo#$project/}/artifacts?page_size=50&with_scan_overview=true" | \
      python3 -c "
import json,sys,datetime
artifacts=json.load(sys.stdin)
for a in artifacts:
    overview=a.get('scan_overview',{})
    for scanner_id, scan_data in (overview or {}).items():
        scan_time=scan_data.get('end_time','')
        status=scan_data.get('scan_status','not_scanned')
        digest=a.get('digest','')[:19]
        tags=[t.get('name','') for t in (a.get('tags') or [])]
        tag_str=','.join(tags[:2]) or 'untagged'
        print(f'{scan_time},{status},{tag_str},{digest}')
        break
" 2>/dev/null || echo "")

    while IFS=',' read -r scan_time scan_status tag_str digest; do
      [ -z "$scan_time" ] && scan_time="1970-01-01T00:00:00Z"
      SCAN_EPOCH=$(date -d "${scan_time%.*}" +%s 2>/dev/null || echo "0")
      DAYS_SINCE=$(( (NOW_EPOCH - SCAN_EPOCH) / 86400 ))

      if [ "$scan_status" = "not_scanned" ]; then
        log "$WARN $project/$repo:$tag_str — NOT SCANNED"
        ((STALE_SCAN_COUNT++))
      elif [ "$DAYS_SINCE" -gt "$SCAN_STALE_DAYS" ]; then
        log "$WARN $project/$repo:$tag_str — scan ${DAYS_SINCE}d old (Trivy DB may be newer)"
        ((STALE_SCAN_COUNT++))
      fi
    done <<< "$ARTIFACTS"
  done <<< "$REPOS"
done <<< "$PROJECTS"

[ "$STALE_SCAN_COUNT" -eq 0 ] && log "$PASS All scanned images are current"
log "Stale/unscanned: $STALE_SCAN_COUNT"

# Section 2: Unused images (no pull in N days)
log ""
log "--- 2. Images Not Pulled in ${STALE_PULL_DAYS}+ Days ---"
UNUSED_COUNT=0

while IFS= read -r project; do
  [ -z "$project" ] && continue
  REPOS=$(harbor_get "projects/$project/repositories?page_size=100" | python3 -c "
import json,sys
for r in json.load(sys.stdin):
    pull_count=r.get('pull_count',0)
    update_time=r.get('update_time','')
    print(r['name'], pull_count, update_time)
" 2>/dev/null || echo "")

  while read -r repo pull_count update_time; do
    [ -z "$repo" ] && continue
    UPDATE_EPOCH=$(date -d "${update_time%.*}" +%s 2>/dev/null || echo "0")
    DAYS_SINCE=$(( (NOW_EPOCH - UPDATE_EPOCH) / 86400 ))

    if [ "$DAYS_SINCE" -gt "$STALE_PULL_DAYS" ] && [ "$pull_count" = "0" ]; then
      log "$WARN $repo: 0 pulls, last updated ${DAYS_SINCE}d ago — candidate for removal"
      ((UNUSED_COUNT++))
    fi
  done <<< "$REPOS"
done <<< "$PROJECTS"

[ "$UNUSED_COUNT" -eq 0 ] && log "$PASS No unused images detected"
log "Unused image candidates: $UNUSED_COUNT"

# Section 3: GC Status
log ""
log "--- 3. Garbage Collection Status ---"
LAST_GC=$(harbor_get "system/gc?page_size=1" | python3 -c "
import json,sys
jobs=json.load(sys.stdin)
if isinstance(jobs,list) and jobs:
    j=jobs[0]
    print(j.get('update_time','')[:10], j.get('job_status','?'))
else:
    print('never run', 'N/A')
" 2>/dev/null || echo "unknown unknown")
GC_DATE=$(echo "$LAST_GC" | awk '{print $1}')
GC_STATUS=$(echo "$LAST_GC" | awk '{print $2}')

if [ "$GC_DATE" != "never" ] && [ -n "$GC_DATE" ]; then
  GC_EPOCH=$(date -d "$GC_DATE" +%s 2>/dev/null || echo "0")
  GC_DAYS=$(( (NOW_EPOCH - GC_EPOCH) / 86400 ))
  if [ "$GC_DAYS" -le 30 ]; then
    log "$PASS Last GC: $GC_DATE (${GC_DAYS}d ago, status: $GC_STATUS)"
  else
    log "$WARN Last GC: $GC_DATE (${GC_DAYS}d ago) — run harbor-gc.sh"
  fi
else
  log "$WARN GC has never run — run harbor-gc.sh"
fi

# Section 4: Storage summary
log ""
log "--- 4. Storage Summary ---"
SYSINFO=$(harbor_get "systeminfo" 2>/dev/null || echo "{}")
TOTAL=$(echo "$SYSINFO" | python3 -c "import json,sys; d=json.load(sys.stdin); print(round(d.get('total_capacity',0)/1073741824,1))" 2>/dev/null || echo "?")
FREE=$(echo "$SYSINFO" | python3 -c "import json,sys; d=json.load(sys.stdin); print(round(d.get('free_space',0)/1073741824,1))" 2>/dev/null || echo "?")
log "Storage: ${FREE}GB free / ${TOTAL}GB total"

log ""
log "=== Maintenance Summary ==="
log "Stale scans: $STALE_SCAN_COUNT | Unused images: $UNUSED_COUNT"
log "Report: $REPORT"
log "Actions: run harbor-gc.sh if GC overdue; re-scan stale images via Harbor UI"
