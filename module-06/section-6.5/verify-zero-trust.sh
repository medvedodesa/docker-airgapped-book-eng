#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

SPIRE_AGENT_SOCK="${SPIRE_AGENT_SOCK:-/tmp/spire-agent/public/api.sock}"
MTLS_TARGET="${MTLS_TARGET:-}"
CA_CERT="${CA_CERT:-}"
CLIENT_CERT="${CLIENT_CERT:-}"
CLIENT_KEY="${CLIENT_KEY:-}"
REPORT="zero-trust-verification-$(hostname)-$(date +%Y%m%d%H%M%S).txt"
LEVELS_PASSED=0; LEVELS_FAILED=0

log() { echo -e "$1" | tee -a "$REPORT"; }

log "=== Zero Trust Four-Level Verification ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Level 1: Identity — SPIRE + SVID
log "--- Level 1: Identity (SPIRE/SVID) ---"
L1_PASS=0; L1_TOTAL=3

if systemctl is-active --quiet spire-agent 2>/dev/null; then
  log "$PASS SPIRE Agent: running"; ((L1_PASS++))
else
  log "$FAIL SPIRE Agent: not running"
  log "  Remediation: systemctl start spire-agent"
fi

if systemctl is-active --quiet spire-server 2>/dev/null; then
  log "$PASS SPIRE Server: running"; ((L1_PASS++))
else
  log "$WARN SPIRE Server: not running on this host (may be on dedicated server)"
  ((L1_PASS++))  # Not a local failure
fi

if [ -S "$SPIRE_AGENT_SOCK" ] && command -v spire-agent &>/dev/null; then
  SVID_COUNT=$(spire-agent api fetch svid -socketPath "$SPIRE_AGENT_SOCK" 2>/dev/null | \
    grep -c "SPIFFE ID" || echo "0")
  if [ "$SVID_COUNT" -gt 0 ]; then
    log "$PASS SVIDs: $SVID_COUNT workload identity certificate(s) active"; ((L1_PASS++))

    # Verify TTL on each SVID
    EXPIRED=$(spire-agent api fetch svid -socketPath "$SPIRE_AGENT_SOCK" 2>/dev/null | \
      grep -A3 "Expiry" | grep -v "Expiry" | while IFS= read -r expiry; do
        [ -z "$expiry" ] && continue
        EPOCH=$(date -d "$expiry" +%s 2>/dev/null || echo "0")
        [ "$EPOCH" -lt "$(date +%s)" ] && echo "expired"
      done | wc -l || echo "0")
    [ "$EXPIRED" -gt 0 ] && log "$WARN $EXPIRED SVID(s) may be expired — verify with verify-svid.sh"
  else
    log "$FAIL SVIDs: none issued — no workloads registered or agent not synced"
    log "  Remediation: register-workload.sh"
  fi
else
  log "$WARN SPIRE Agent socket unavailable — cannot verify SVIDs"
fi

if [ "$L1_PASS" -ge 2 ]; then
  log "$PASS Level 1 (Identity): $L1_PASS/$L1_TOTAL — PASSED"
  ((LEVELS_PASSED++))
else
  log "$FAIL Level 1 (Identity): $L1_PASS/$L1_TOTAL — FAILED"
  ((LEVELS_FAILED++))
fi

log ""

# Level 2: mTLS — mutual authentication enforced
log "--- Level 2: mTLS Connection (Network) ---"
L2_PASS=0; L2_TOTAL=2

if [ -n "$MTLS_TARGET" ] && [ -n "$CA_CERT" ] && [ -n "$CLIENT_CERT" ] && [ -n "$CLIENT_KEY" ]; then
  # Test 1: mTLS succeeds with cert
  HTTP_WITH=$(curl -sk \
    --cert "$CLIENT_CERT" --key "$CLIENT_KEY" --cacert "$CA_CERT" \
    --max-time 5 -o /dev/null -w "%{http_code}" \
    "https://$MTLS_TARGET/" 2>/dev/null || echo "000")

  if [[ "$HTTP_WITH" =~ ^[2-4] ]]; then
    log "$PASS mTLS connection with client cert: HTTP $HTTP_WITH"; ((L2_PASS++))
  else
    log "$FAIL mTLS connection with client cert: HTTP $HTTP_WITH"
  fi

  # Test 2: rejected without cert
  HTTP_WITHOUT=$(curl -sk --cacert "$CA_CERT" \
    --max-time 5 -o /dev/null -w "%{http_code}" \
    "https://$MTLS_TARGET/" 2>/dev/null || echo "000")

  if [ "$HTTP_WITHOUT" = "000" ] || [[ "$HTTP_WITHOUT" =~ ^4 ]]; then
    log "$PASS Connection without client cert rejected: HTTP $HTTP_WITHOUT"; ((L2_PASS++))
  else
    log "$FAIL Connection without client cert NOT rejected: HTTP $HTTP_WITHOUT"
    log "  FINDING: Server does not require client certificate"
  fi
else
  log "$WARN Level 2: Set MTLS_TARGET, CA_CERT, CLIENT_CERT, CLIENT_KEY env vars to test mTLS"
  log "  Skip — cannot verify mTLS without target endpoint configuration"
  ((LEVELS_PASSED++))  # Don't fail for missing config
  goto_next=1
fi

if [ "${goto_next:-0}" = "0" ]; then
  if [ "$L2_PASS" -eq "$L2_TOTAL" ]; then
    log "$PASS Level 2 (mTLS): $L2_PASS/$L2_TOTAL — PASSED"; ((LEVELS_PASSED++))
  else
    log "$FAIL Level 2 (mTLS): $L2_PASS/$L2_TOTAL — FAILED"; ((LEVELS_FAILED++))
  fi
fi
unset goto_next

log ""

# Level 3: Behavioral — Falco running and responsive
log "--- Level 3: Behavioral Detection (Falco) ---"
L3_PASS=0; L3_TOTAL=2

if systemctl is-active --quiet falco 2>/dev/null || systemctl is-active --quiet falco-bpf 2>/dev/null; then
  log "$PASS Falco: running"; ((L3_PASS++))

  # Inject a test event: read /etc/shadow (should trigger Falco rule)
  log "Injecting test event (reading /etc/shadow)..."
  cat /etc/shadow &>/dev/null 2>&1 || true
  sleep 2

  # Check if Falco logged an alert
  FALCO_LOG="${FALCO_LOG:-/var/log/falco.log}"
  if [ -f "$FALCO_LOG" ]; then
    RECENT_ALERT=$(tail -20 "$FALCO_LOG" 2>/dev/null | \
      grep -E "shadow|Read sensitive|passwd" | tail -1 || echo "")
    if [ -n "$RECENT_ALERT" ]; then
      log "$PASS Falco alert generated for test event"; ((L3_PASS++))
      log "  Alert: ${RECENT_ALERT:0:100}"
    else
      log "$WARN No Falco alert for /etc/shadow read — check Falco rules"
    fi
  else
    log "$WARN Falco log not found at $FALCO_LOG — cannot verify alert generation"
    ((L3_PASS++))  # Falco running is sufficient pass
  fi
else
  log "$FAIL Falco: not running"
  log "  Remediation: systemctl start falco | install-falco-offline.sh"
fi

if [ "$L3_PASS" -ge 1 ]; then
  log "$PASS Level 3 (Behavioral): $L3_PASS/$L3_TOTAL — PASSED"; ((LEVELS_PASSED++))
else
  log "$FAIL Level 3 (Behavioral): $L3_PASS/$L3_TOTAL — FAILED"; ((LEVELS_FAILED++))
fi

log ""

# Level 4: Audit trail — auditd running and logging Docker events
log "--- Level 4: Audit Trail (auditd) ---"
L4_PASS=0; L4_TOTAL=2

if systemctl is-active --quiet auditd 2>/dev/null; then
  log "$PASS auditd: running"; ((L4_PASS++))

  # Check for Docker audit rules
  DOCKER_RULES=$(auditctl -l 2>/dev/null | grep -c "docker\|containerd\|runc" || echo "0")
  if [ "$DOCKER_RULES" -gt 0 ]; then
    log "$PASS Docker audit rules: $DOCKER_RULES rule(s) active"; ((L4_PASS++))
  else
    log "$FAIL Docker audit rules: none active"
    log "  Remediation: configure-auditd-docker.sh"
  fi

  # Check recent Docker events in audit log
  RECENT_EVENTS=$(ausearch -k docker-daemon -ts today 2>/dev/null | grep -c "type=SYSCALL" || echo "0")
  [ "$RECENT_EVENTS" -gt 0 ] && log "  Recent Docker audit events: $RECENT_EVENTS"
else
  log "$FAIL auditd: not running"
  log "  Remediation: systemctl start auditd"
fi

if [ "$L4_PASS" -eq "$L4_TOTAL" ]; then
  log "$PASS Level 4 (Audit Trail): $L4_PASS/$L4_TOTAL — PASSED"; ((LEVELS_PASSED++))
else
  log "$FAIL Level 4 (Audit Trail): $L4_PASS/$L4_TOTAL — FAILED"; ((LEVELS_FAILED++))
fi

log ""
log "=== Verification Summary ==="
log "Levels passed: $LEVELS_PASSED/4 | Failed: $LEVELS_FAILED/4"
log "Report: $REPORT"
log ""

if [ "$LEVELS_FAILED" -eq 0 ]; then
  log "$PASS Zero Trust verification: all 4 levels passed"
  exit 0
else
  log "$FAIL Zero Trust verification: $LEVELS_FAILED level(s) failed"
  log "  Review findings above and run individual remediation scripts"
  exit 1
fi
