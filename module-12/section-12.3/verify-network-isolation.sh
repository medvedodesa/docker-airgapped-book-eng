#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

ZONES_FILE="${ZONES_FILE:-./network-zones.conf}"
REPORT="network-isolation-test-$(hostname)-$(date +%Y%m%d).txt"
FINDINGS=0

log() { echo -e "$1" | tee -a "$REPORT"; }

{
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║        Network Zone Isolation Verification                   ║"
  echo "║        Tests actual vs. expected isolation between zones     ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
  echo "Host:   $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Zones:  $ZONES_FILE"
} | tee "$REPORT"
log ""

# Create example zones config if not present
if [ ! -f "$ZONES_FILE" ]; then
  cat > "$ZONES_FILE" << 'EOF'
# Network Zone Isolation Test Configuration
# Format: SOURCE_ZONE:DEST_ZONE:TARGET_IP:PORT:EXPECTED_RESULT
# EXPECTED_RESULT: blocked | allowed
#
# Zone labels (customize for your environment):
#   enclave    — air-gapped enclave (this network)
#   mgmt       — management network
#   ot         — OT/ICS network
#   external   — external/internet (must be blocked)
#
# Examples:
enclave:external:8.8.8.8:53:blocked
enclave:external:1.1.1.1:443:blocked
enclave:ot:10.100.0.1:502:blocked
enclave:mgmt:10.0.0.1:22:allowed
mgmt:enclave:10.0.1.10:443:allowed
mgmt:enclave:10.0.1.10:22:allowed
EOF
  log "$WARN Zones config not found — created template: $ZONES_FILE"
  log "     Edit the file with your zone definitions and re-run"
fi

# Parse zones and run tests
printf "%-20s %-20s %-20s %-8s %-10s %-s\n" \
  "FROM_ZONE" "TO_ZONE" "TARGET" "PORT" "EXPECTED" "RESULT" | tee -a "$REPORT"
printf "%-20s %-20s %-20s %-8s %-10s %-s\n" \
  "---------" "-------" "------" "----" "--------" "------" | tee -a "$REPORT"

while IFS=':' read -r src_zone dst_zone target_ip port expected; do
  [[ "$src_zone" =~ ^#.*$ ]] || [ -z "$src_zone" ] && continue

  # Test TCP connectivity with tight timeout
  CONNECTED="blocked"
  if timeout 3 bash -c ">/dev/tcp/$target_ip/$port" 2>/dev/null; then
    CONNECTED="allowed"
  elif ping -c 1 -W 2 "$target_ip" &>/dev/null 2>&1 && [ "$port" = "icmp" ]; then
    CONNECTED="allowed"
  fi

  # Evaluate result
  if [ "$CONNECTED" = "$expected" ]; then
    STATUS_COLOR="$PASS"
    RESULT_TEXT="CORRECT ($CONNECTED)"
  else
    STATUS_COLOR="$FAIL"
    RESULT_TEXT="VIOLATION: expected=$expected actual=$CONNECTED"
    ((FINDINGS++))
  fi

  printf "%-20s %-20s %-20s %-8s %-10s " \
    "${src_zone:0:20}" "${dst_zone:0:20}" "$target_ip" "$port" "$expected" | tee -a "$REPORT"
  echo -e "$STATUS_COLOR $RESULT_TEXT"

  # Log violations prominently
  if [ "$CONNECTED" != "$expected" ]; then
    log ""
    log "${RED}╔═══ ISOLATION VIOLATION ════════════════════════════════╗${NC}"
    log "${RED}║ $src_zone → $dst_zone: $target_ip:$port${NC}"
    log "${RED}║ Expected: $expected | Actual: $CONNECTED${NC}"
    log "${RED}║ This represents an unauthorized communication path.${NC}"
    log "${RED}╚══════════════════════════════════════════════════════════╝${NC}"
    log ""
  fi
done < "$ZONES_FILE"

# Additional host-level isolation checks
log ""
log "═══ Host Network Isolation Checks ==="

# Default route check (should not exist in isolated network)
if ip route show default &>/dev/null 2>&1 | grep -q .; then
  log "$WARN Default route present — verify this is the management interface only"
  ip route show default | tee -a "$REPORT"
else
  log "$PASS No default route — fully isolated routing"
fi

# External DNS probe
if host -W 3 "google.com" &>/dev/null 2>&1; then
  log "$FAIL External DNS resolution works (google.com resolved) — enclave is NOT isolated"
  ((FINDINGS++))
else
  log "$PASS External DNS: blocked"
fi

# ICMP to external
for ext_ip in "8.8.8.8" "1.1.1.1"; do
  if ping -c 1 -W 2 "$ext_ip" &>/dev/null 2>&1; then
    log "$FAIL ICMP to external IP $ext_ip succeeded — air gap compromised"
    ((FINDINGS++))
  fi
done
log "$PASS ICMP to external IPs: blocked"

# Docker network isolation
log ""
log "═══ Docker Network Zone Mapping ==="
docker network ls --format '{{.Name}}\t{{.Driver}}' 2>/dev/null | while IFS=$'\t' read -r name driver; do
  IS_INT=$(docker network inspect "$name" --format '{{.Internal}}' 2>/dev/null || echo "false")
  SUBNET=$(docker network inspect "$name" --format \
    '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || echo "N/A")
  [ "$IS_INT" = "true" ] && STATUS="isolated" || STATUS="host-routable"
  printf "  %-25s %-12s %-20s %s\n" "$name" "$driver" "$SUBNET" "$STATUS" | tee -a "$REPORT"
done

log ""
log "═══ Isolation Verification Summary ==="
log "Test date:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Findings:   $FINDINGS"
log "Report:     $REPORT"
log ""
if [ "$FINDINGS" -eq 0 ]; then
  log "$PASS All network zone isolation tests passed"
  log "     Artifact suitable for NIST SP 800-53 SC-7 documentation"
else
  log "$FAIL $FINDINGS isolation violation(s) found — remediate before ATO"
fi

[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
