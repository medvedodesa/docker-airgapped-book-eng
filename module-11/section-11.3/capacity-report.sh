#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"

PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus.internal:9090}"
HOSTS_FILE="${HOSTS_FILE:-./infrastructure-hosts.txt}"
SSH_USER="${SSH_USER:-root}"
REPORT="capacity-report-$(date +%Y%m%d).txt"
WARN_THRESHOLD=80
CRIT_THRESHOLD=90
PREDICTION_DAYS=30

prom_query() {
  curl -s "$PROMETHEUS_URL/api/v1/query" \
    --data-urlencode "query=$1" 2>/dev/null | \
    python3 -c "
import json,sys
d=json.load(sys.stdin)
results=d.get('data',{}).get('result',[])
for r in results:
    labels=r.get('metric',{})
    val=r.get('value',[0,''])[1]
    print(labels.get('hostname',labels.get('instance','?')), val)
" 2>/dev/null || echo ""
}

log()  { echo -e "$1" | tee -a "$REPORT"; }

log "=== Infrastructure Capacity Report ==="
log "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Prometheus: $PROMETHEUS_URL"
log ""

# Check Prometheus availability
if ! curl -sk --max-time 5 "$PROMETHEUS_URL/-/healthy" &>/dev/null 2>&1; then
  log "${YELLOW}[WARN]${NC} Prometheus unreachable — using local disk checks only"
  USE_PROMETHEUS=false
else
  USE_PROMETHEUS=true
  log "${GREEN}[PASS]${NC} Prometheus: reachable"
fi

log ""
log "--- Disk Utilization ---"
printf "%-30s %-15s %-10s %-10s %-15s\n" "HOST" "MOUNT" "USED%" "AVAIL_GB" "DAYS_LEFT" | tee -a "$REPORT"
printf "%-30s %-15s %-10s %-10s %-15s\n" "----" "-----" "-----" "--------" "---------" | tee -a "$REPORT"

if [ "$USE_PROMETHEUS" = "true" ]; then
  # Query Prometheus for all hosts
  DISK_DATA=$(prom_query "round(node_filesystem_used_bytes{mountpoint=~\"/|/var|/data\"} / node_filesystem_size_bytes{mountpoint=~\"/|/var|/data\"} * 100, 0.1)" || echo "")
  FREE_DATA=$(prom_query "round(node_filesystem_avail_bytes{mountpoint=\"/\"} / 1024 / 1024 / 1024, 1)" || echo "")
  PREDICT_DATA=$(prom_query "round(predict_linear(node_filesystem_avail_bytes{mountpoint=\"/\"}[7d], ${PREDICTION_DAYS}*24*3600) / 1024 / 1024 / 1024, 1)" || echo "")

  echo "$DISK_DATA" | while read -r host pct; do
    [ -z "$host" ] && continue
    free_gb=$(echo "$FREE_DATA" | grep "^$host " | awk '{print $2}' || echo "?")
    predict_gb=$(echo "$PREDICT_DATA" | grep "^$host " | awk '{print $2}' || echo "?")

    if [[ "$pct" =~ ^[0-9] ]]; then
      pct_int="${pct%.*}"
      if [ "${pct_int:-0}" -ge "$CRIT_THRESHOLD" ]; then
        STATUS="${RED}CRIT${NC}"
      elif [ "${pct_int:-0}" -ge "$WARN_THRESHOLD" ]; then
        STATUS="${YELLOW}WARN${NC}"
      else
        STATUS="${GREEN}OK${NC}"
      fi
      printf "%-30s %-15s %-10s %-10s " "${host:0:30}" "/" "$pct%" "${free_gb}GB" | tee -a "$REPORT"
      echo -e "$STATUS"
    fi
  done
fi

# Local disk check (always)
log ""
log "--- Local Host Filesystem ---"
df -h | grep -v "tmpfs\|devtmpfs\|overlay\|shm\|udev" | tail -n +2 | \
  while read -r fs size used avail pct mount; do
    pct_int="${pct%%%}"
    if [ "${pct_int:-0}" -ge "$CRIT_THRESHOLD" ]; then
      echo -e "$WARN $mount: ${pct} used (${avail} free) — CRITICAL" | tee -a "$REPORT"
    elif [ "${pct_int:-0}" -ge "$WARN_THRESHOLD" ]; then
      echo -e "$WARN $mount: ${pct} used (${avail} free) — WARNING" | tee -a "$REPORT"
    else
      echo -e "$PASS $mount: ${pct} used (${avail} free)" | tee -a "$REPORT"
    fi
  done

# Harbor storage
log ""
log "--- Harbor Storage ---"
if [ -n "${HARBOR_PASSWORD:-}" ]; then
  SYSINFO=$(curl -sk -u "${HARBOR_USER:-admin}:$HARBOR_PASSWORD" \
    "https://${HARBOR_HOST:-harbor.internal}/api/v2.0/systeminfo" 2>/dev/null || echo "{}")
  TOTAL_GB=$(echo "$SYSINFO" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(round(d.get('total_capacity',0)/1024/1024/1024,1))
" 2>/dev/null || echo "0")
  FREE_GB=$(echo "$SYSINFO" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(round(d.get('free_space',0)/1024/1024/1024,1))
" 2>/dev/null || echo "0")
  if [ "${TOTAL_GB:-0}" != "0" ]; then
    USED_GB=$(python3 -c "print(round($TOTAL_GB - $FREE_GB, 1))")
    PCT=$(python3 -c "print(round(($TOTAL_GB - $FREE_GB) / $TOTAL_GB * 100, 1))")
    log "Harbor blobs: ${USED_GB}GB / ${TOTAL_GB}GB (${PCT}%)"
    [ "${PCT%.*}" -ge "$WARN_THRESHOLD" ] && \
      log "$WARN Harbor storage above ${WARN_THRESHOLD}% — run harbor-gc.sh"
  fi
else
  log "$WARN Set HARBOR_PASSWORD to check Harbor storage"
fi

# Summary
log ""
log "=== Capacity Summary ==="
log "Timestamp: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Warn threshold: ${WARN_THRESHOLD}% | Crit threshold: ${CRIT_THRESHOLD}%"
log "Report: $REPORT"
log "Prometheus dashboards: $PROMETHEUS_URL (predict_linear panels)"
