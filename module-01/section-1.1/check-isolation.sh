#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT_FILE="isolation-report-$(hostname)-$(date +%Y%m%d).txt"
FINDINGS=0

log() { echo -e "$1" | tee -a "$REPORT_FILE"; }

log "=== Air Gap Isolation Check ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ) | Kernel: $(uname -r)"
log ""

# Check 1: default route pointing to external gateway
log "--- Check 1: Default Route ---"
if ip route show | grep -q "^default"; then
  GW=$(ip route show | awk '/^default/ {print $3}' | head -1)
  log "$FAIL Default route found: gateway $GW"
  ((FINDINGS++))
else
  log "$PASS No default route — no path to external networks"
fi

# Check 2: routes to RFC-1918-external ranges (non-RFC1918 CIDRs)
log ""
log "--- Check 2: External IP Routes ---"
EXTERNAL_ROUTES=$(ip route show | awk '{print $1}' | grep -v '^\(10\.\|172\.\(1[6-9]\|2[0-9]\|3[01]\)\.\|192\.168\.\|127\.\|169\.254\.\|::1\|fe80\|default\|local\|broadcast\|multicast\)' | grep -v '^[a-z]' || true)
if [ -n "$EXTERNAL_ROUTES" ]; then
  log "$FAIL External routes detected:"
  echo "$EXTERNAL_ROUTES" | tee -a "$REPORT_FILE"
  ((FINDINGS++))
else
  log "$PASS No routes to external IP ranges"
fi

# Check 3: active established connections to external IPs
log ""
log "--- Check 3: Active External Connections ---"
if command -v ss &>/dev/null; then
  EXTCONN=$(ss -tn state established 2>/dev/null | awk 'NR>1 {print $4}' | grep -v '^\(10\.\|172\.\(1[6-9]\|2[0-9]\|3[01]\)\.\|192\.168\.\|127\.\|::1\)' || true)
else
  EXTCONN=$(netstat -tn 2>/dev/null | awk '/ESTABLISHED/ {print $5}' | grep -v '^\(10\.\|172\.\(1[6-9]\|2[0-9]\|3[01]\)\.\|192\.168\.\|127\.\|::1\)' || true)
fi
if [ -n "$EXTCONN" ]; then
  log "$FAIL Active external connections found:"
  echo "$EXTCONN" | tee -a "$REPORT_FILE"
  ((FINDINGS++))
else
  log "$PASS No active established connections to external IPs"
fi

# Check 4: DNS resolvers — must not be public resolvers
log ""
log "--- Check 4: DNS Resolver Configuration ---"
PUBLIC_DNS=("8.8.8.8" "8.8.4.4" "1.1.1.1" "1.0.0.1" "9.9.9.9" "208.67.222.222")
RESOLVERS=$(grep "^nameserver" /etc/resolv.conf | awk '{print $2}' || true)
EXTERNAL_DNS=0
for ns in $RESOLVERS; do
  for pub in "${PUBLIC_DNS[@]}"; do
    if [ "$ns" = "$pub" ]; then
      log "$FAIL Public DNS resolver configured: $ns"
      ((FINDINGS++)); ((EXTERNAL_DNS++))
    fi
  done
done
[ "$EXTERNAL_DNS" -eq 0 ] && log "$PASS No public DNS resolvers configured"

# Check 5: listening services on non-loopback interfaces
log ""
log "--- Check 5: Externally Listening Services ---"
if command -v ss &>/dev/null; then
  EXT_LISTEN=$(ss -tlnp | awk 'NR>1 && $4 !~ /127\.|::1/ {print $4, $6}' | grep -v "0\.0\.0\.0:22\b" || true)
else
  EXT_LISTEN=$(netstat -tlnp 2>/dev/null | awk 'NR>2 && $4 !~ /127\.|::1/ {print $4, $7}' | grep -v ":22 " || true)
fi
if [ -n "$EXT_LISTEN" ]; then
  log "$WARN Services listening on external interfaces (review required):"
  echo "$EXT_LISTEN" | tee -a "$REPORT_FILE"
else
  log "$PASS No unexpected services listening on external interfaces"
fi

# Check 6: connectivity test to known external IPs
log ""
log "--- Check 6: Connectivity Probe to External IPs ---"
EXTERNAL_TARGETS=("8.8.8.8" "1.1.1.1" "9.9.9.9")
REACHABLE=0
for target in "${EXTERNAL_TARGETS[@]}"; do
  if ping -c 1 -W 2 "$target" &>/dev/null 2>&1; then
    log "$FAIL External host reachable: $target"
    ((FINDINGS++)); ((REACHABLE++))
  fi
done
[ "$REACHABLE" -eq 0 ] && log "$PASS External hosts not reachable (ping)"

log ""
log "=== Summary ==="
log "Total findings: $FINDINGS"
if [ "$FINDINGS" -eq 0 ]; then
  log "$PASS C-1.1-1: PASS — Host is isolated from external networks"
  log "Report saved: $REPORT_FILE"
  exit 0
else
  log "$FAIL C-1.1-1: FAIL — $FINDINGS isolation finding(s) detected"
  log "Report saved: $REPORT_FILE"
  exit 1
fi
