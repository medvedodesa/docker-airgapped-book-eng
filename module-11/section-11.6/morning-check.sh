#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; BLUE='\033[0;34m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus.internal:9090}"
ALERTMANAGER_URL="${ALERTMANAGER_URL:-http://alertmanager.internal:9093}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
HOSTS_FILE="${HOSTS_FILE:-./infrastructure-hosts.txt}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/airgap}"
BACKUP_MAX_AGE_HOURS="${BACKUP_MAX_AGE_HOURS:-26}"
DISK_WARN_PCT="${DISK_WARN_PCT:-80}"

REPORT="morning-check-$(hostname)-$(date +%Y%m%d).txt"

log()  { echo -e "$1" | tee -a "$REPORT"; }
section() { log ""; log "${BLUE}━━━ $1 ━━━${NC}"; }

{
  echo "╔════════════════════════════════════════════════╗"
  echo "║      Infrastructure Morning Status Report      ║"
  echo "╚════════════════════════════════════════════════╝"
  echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ) | Host: $(hostname)"
} | tee "$REPORT"

TOTAL_ISSUES=0

# Section 1: Active Alerts
section "1. Active Alerts"
ALERTS=$(curl -s --max-time 5 "$ALERTMANAGER_URL/api/v2/alerts?active=true&silenced=false" 2>/dev/null || echo "[]")
ALERT_COUNT=$(echo "$ALERTS" | python3 -c "
import json,sys
alerts=json.load(sys.stdin)
print(len([a for a in alerts if isinstance(a,dict) and a.get('status',{}).get('state')=='active']))
" 2>/dev/null || echo "?")

if [ "$ALERT_COUNT" = "0" ]; then
  log "$PASS Alertmanager: 0 active alerts"
elif [ "$ALERT_COUNT" = "?" ]; then
  log "$WARN Alertmanager: unreachable at $ALERTMANAGER_URL"
  ((TOTAL_ISSUES++))
else
  log "$FAIL Alertmanager: $ALERT_COUNT active alert(s)"
  ((TOTAL_ISSUES++))
  echo "$ALERTS" | python3 -c "
import json,sys
alerts=json.load(sys.stdin)
for a in alerts[:5]:
    name=a.get('labels',{}).get('alertname','?')
    sev=a.get('labels',{}).get('severity','?')
    print(f'  → {sev}: {name}')
" 2>/dev/null | tee -a "$REPORT"
fi

# Section 2: Host Availability
section "2. Host Availability"
if [ -f "$HOSTS_FILE" ]; then
  while IFS=' ' read -r host _; do
    [[ "$host" =~ ^#.*$ ]] || [ -z "$host" ] && continue
    if ping -c 1 -W 2 "$host" &>/dev/null 2>&1; then
      log "$PASS $host: reachable"
    else
      log "$FAIL $host: UNREACHABLE"
      ((TOTAL_ISSUES++))
    fi
  done < "$HOSTS_FILE"
else
  log "$WARN hosts file not found: $HOSTS_FILE — add hosts for availability check"
fi

# Section 3: Container Health
section "3. Container Health"
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  UNHEALTHY=$(docker ps --format '{{.Names}}\t{{.Status}}' 2>/dev/null | \
    grep -v "healthy\|Up [0-9]" | grep -v "^$" | grep -v "Exited" || true)
  EXITED=$(docker ps -a --format '{{.Names}}\t{{.Status}}' 2>/dev/null | \
    grep "^[^|]*Exited" | grep -v "restart" || true)
  RUNNING=$(docker ps -q 2>/dev/null | wc -l)

  log "$PASS Running containers: $RUNNING"
  if [ -n "$UNHEALTHY" ]; then
    log "$WARN Unhealthy containers:"
    echo "$UNHEALTHY" | head -10 | tee -a "$REPORT"
    ((TOTAL_ISSUES++))
  fi
  if [ -n "$EXITED" ]; then
    log "$WARN Exited containers:"
    echo "$EXITED" | head -5 | tee -a "$REPORT"
  fi
fi

# Section 4: Disk Status
section "4. Disk Status"
df -h | grep -v "tmpfs\|devtmpfs\|overlay\|shm\|udev" | tail -n +2 | \
  while read -r fs size used avail pct mount; do
    pct_int="${pct%%%}"
    if [ "${pct_int:-0}" -ge 90 ]; then
      log "$FAIL $mount: ${pct} — CRITICAL"
      ((TOTAL_ISSUES++)) 2>/dev/null || true
    elif [ "${pct_int:-0}" -ge "$DISK_WARN_PCT" ]; then
      log "$WARN $mount: ${pct} — WARNING"
    else
      log "$PASS $mount: ${pct}"
    fi
  done

# Section 5: Backup Age
section "5. Backup Age"
LATEST_BACKUP=$(find "$BACKUP_DIR" -name "backup.log" 2>/dev/null | \
  xargs -r stat -c '%Y %n' 2>/dev/null | sort -rn | head -1 | awk '{print $1}' || echo "0")
if [ "$LATEST_BACKUP" != "0" ]; then
  AGE_HOURS=$(( ( $(date +%s) - LATEST_BACKUP ) / 3600 ))
  if [ "$AGE_HOURS" -le "$BACKUP_MAX_AGE_HOURS" ]; then
    log "$PASS Last backup: ${AGE_HOURS}h ago (within ${BACKUP_MAX_AGE_HOURS}h threshold)"
  else
    log "$FAIL Last backup: ${AGE_HOURS}h ago — exceeds ${BACKUP_MAX_AGE_HOURS}h threshold"
    ((TOTAL_ISSUES++))
  fi
else
  log "$WARN No backup log found in $BACKUP_DIR"
  ((TOTAL_ISSUES++))
fi

# Section 6: Key Services HTTP
section "6. Service Reachability"
SERVICES=("https://harbor.internal:443" "https://vault.internal:8200/v1/sys/health" "https://gitlab.internal:443")
for svc_url in "${SERVICES[@]}"; do
  SVC_NAME=$(echo "$svc_url" | sed 's|https://||' | cut -d: -f1)
  HTTP=$(curl -sk --max-time 5 -o /dev/null -w "%{http_code}" "$svc_url" 2>/dev/null || echo "000")
  if [[ "$HTTP" =~ ^[23] ]]; then
    log "$PASS $SVC_NAME: HTTP $HTTP"
  else
    log "$FAIL $SVC_NAME: HTTP $HTTP — check service"
    ((TOTAL_ISSUES++))
  fi
done

# Summary
log ""
log "════════════════════════════════════════"
if [ "$TOTAL_ISSUES" -eq 0 ]; then
  log "$PASS Morning check: ALL CLEAR — no issues found"
else
  log "$FAIL Morning check: $TOTAL_ISSUES issue(s) require attention"
fi
log "Report: $REPORT"
log "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

exit "$( [ "$TOTAL_ISSUES" -gt 0 ] && echo 1 || echo 0 )"
