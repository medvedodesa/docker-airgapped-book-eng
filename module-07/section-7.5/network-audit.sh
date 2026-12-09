#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

BASELINE="${BASELINE:-/var/lib/airgap/network-baseline.json}"
REPORT="network-audit-$(hostname)-$(date +%Y%m%d).txt"
FINDINGS=0

log() { echo -e "$1" | tee -a "$REPORT"; }

log "=== Docker Network Configuration Audit ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Collect current state
CURRENT_NETWORKS=$(docker network ls --format '{{.ID}}:{{.Name}}:{{.Driver}}' 2>/dev/null || echo "")

log "--- Network Inventory ---"
printf "%-25s %-12s %-20s %-10s\n" "NAME" "DRIVER" "SUBNET" "INTERNAL" | tee -a "$REPORT"
NETWORK_JSON="{}"
declare -A NET_MAP

while IFS=':' read -r net_id net_name driver; do
  [ -z "$net_id" ] && continue
  INFO=$(docker network inspect "$net_id" 2>/dev/null || echo "[{}]")
  SUBNET=$(echo "$INFO" | python3 -c "
import json,sys; n=json.load(sys.stdin)
c=n[0].get('IPAM',{}).get('Config',[])
print(c[0].get('Subnet','none') if c else 'none')
" 2>/dev/null || echo "none")
  INTERNAL=$(echo "$INFO" | python3 -c "
import json,sys; n=json.load(sys.stdin); print(n[0].get('Internal',False))
" 2>/dev/null || echo "false")

  printf "%-25s %-12s %-20s %-10s\n" "${net_name:0:25}" "$driver" "$SUBNET" "$INTERNAL" | tee -a "$REPORT"
  NET_MAP["$net_name"]="$SUBNET:$INTERNAL:$driver"
done <<< "$CURRENT_NETWORKS"

# Compare against baseline
log ""
log "--- Baseline Comparison ---"
if [ -f "$BASELINE" ]; then
  BASELINE_NETWORKS=$(python3 -c "
import json
d=json.load(open('$BASELINE'))
for name, info in d.get('networks',{}).items():
    print(name)
" 2>/dev/null || echo "")

  # Check for new networks not in baseline
  while IFS=':' read -r _ net_name _; do
    [ -z "$net_name" ] && continue
    if ! echo "$BASELINE_NETWORKS" | grep -qx "$net_name"; then
      log "$WARN New network not in baseline: $net_name"
      ((FINDINGS++))
    fi
  done <<< "$CURRENT_NETWORKS"

  # Check for missing networks from baseline
  while IFS= read -r bnet; do
    [ -z "$bnet" ] && continue
    if ! echo "$CURRENT_NETWORKS" | grep -q ":$bnet:"; then
      log "$WARN Baseline network missing: $bnet"
    fi
  done <<< "$BASELINE_NETWORKS"
else
  log "$WARN No baseline found at $BASELINE — creating baseline"
  mkdir -p "$(dirname "$BASELINE")"
  python3 -c "
import json
networks = {}
$(for name in "${!NET_MAP[@]}"; do
    IFS=':' read -r subnet internal driver <<< "${NET_MAP[$name]}"
    echo "networks['$name'] = {'subnet': '$subnet', 'internal': '$internal', 'driver': '$driver'}"
done)
print(json.dumps({'networks': networks, 'created': '$(date -u +%Y-%m-%dT%H:%M:%SZ)', 'host': '$(hostname)'}))
" > "$BASELINE" 2>/dev/null || true
  log "Baseline saved: $BASELINE"
fi

# Audit findings
log ""
log "--- Security Findings ---"
while IFS=':' read -r net_id net_name driver; do
  [ -z "$net_id" ] && continue
  # Production networks should be internal
  if [ "$driver" = "bridge" ] && [[ "$net_name" != "bridge" ]] && \
     [[ "$net_name" != *"mgmt"* ]] && [[ "$net_name" != *"management"* ]]; then
    IS_INT="${NET_MAP[$net_name]:-}"
    if echo "$IS_INT" | grep -q ":false:"; then
      log "$WARN $net_name: bridge network with internal=false"
    fi
  fi
done <<< "$CURRENT_NETWORKS"

log ""
log "=== Summary ==="
log "Findings: $FINDINGS | Report: $REPORT"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
