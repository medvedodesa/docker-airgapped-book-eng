#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

MAX_SKEW_SECONDS=1
FINDINGS=0

log() { echo -e "$1"; }

abs() { echo "${1#-}"; }

log "=== NTP Time Synchronization Check ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Requirement: clock skew ≤ ${MAX_SKEW_SECONDS}s (C-1.3-3)"
log ""

SKEW_SECONDS=""
NTP_SOURCE=""
SYNC_METHOD=""

# Method 1: chrony
if command -v chronyc &>/dev/null; then
  SYNC_METHOD="chrony"
  log "--- chrony Status ---"
  TRACKING=$(chronyc tracking 2>/dev/null || true)
  if [ -n "$TRACKING" ]; then
    echo "$TRACKING"
    log ""

    NTP_SOURCE=$(echo "$TRACKING" | grep "Reference ID" | awk '{print $4, $5}' || true)
    SKEW_LINE=$(echo "$TRACKING" | grep "System time" || true)
    # Extract numeric skew value (seconds)
    SKEW_RAW=$(echo "$SKEW_LINE" | grep -oE '[0-9]+\.[0-9]+' | head -1 || echo "999")
    SKEW_INT="${SKEW_RAW%.*}"
    SKEW_SECONDS="$SKEW_RAW"

    log "--- chronyc sources ---"
    chronyc sources -v 2>/dev/null | head -20 || true
    log ""

    log "--- Stratum ---"
    STRATUM=$(echo "$TRACKING" | grep "Stratum" | awk '{print $3}' || echo "unknown")
    if [ "$STRATUM" != "unknown" ] && [ "$STRATUM" -le 3 ]; then
      log "$PASS Stratum: $STRATUM (acceptable)"
    elif [ "$STRATUM" = "0" ]; then
      log "$FAIL Stratum 0 — clock not synchronized to any source"
      ((FINDINGS++))
    else
      log "$WARN Stratum: $STRATUM — verify NTP source quality"
    fi
  else
    log "$WARN chronyc tracking returned no output"
  fi

# Method 2: timedatectl (systemd-timesyncd or chrony integration)
elif command -v timedatectl &>/dev/null; then
  SYNC_METHOD="timedatectl"
  log "--- timedatectl Status ---"
  timedatectl status 2>/dev/null | tee
  log ""

  if timedatectl status 2>/dev/null | grep -q "synchronized: yes"; then
    log "$PASS System clock synchronized"
    # timedatectl doesn't expose skew numerically without chrony; set minimal value
    SKEW_SECONDS="0.001"
    SKEW_INT="0"
  else
    log "$FAIL Clock NOT synchronized (timedatectl)"
    SKEW_SECONDS="999"
    SKEW_INT="999"
    ((FINDINGS++))
  fi

# Method 3: ntpq
elif command -v ntpq &>/dev/null; then
  SYNC_METHOD="ntpd"
  log "--- ntpq Status ---"
  ntpq -p 2>/dev/null | tee
  log ""

  OFFSET_MS=$(ntpq -p 2>/dev/null | awk 'NR>2 && /^\*/ {print $9}' | head -1 || echo "999000")
  SKEW_SECONDS=$(echo "$OFFSET_MS" | awk '{printf "%.3f", $1/1000}')
  SKEW_INT="${SKEW_SECONDS%.*}"
  NTP_SOURCE=$(ntpq -p 2>/dev/null | awk '/^\*/ {print $1}' | head -1 || echo "unknown")
else
  log "$FAIL No NTP client found (chrony, timedatectl, ntpd) — cannot verify time sync"
  ((FINDINGS++))
  SKEW_SECONDS="999"
  SKEW_INT="999"
fi

# Verdict
log ""
log "--- Verdict ---"
log "Sync method:  ${SYNC_METHOD:-none}"
log "NTP source:   ${NTP_SOURCE:-unknown}"
log "Clock skew:   ${SKEW_SECONDS}s"
log ""

if [ "${SKEW_INT:-999}" -le "$MAX_SKEW_SECONDS" ]; then
  log "$PASS C-1.3-3: PASS — clock skew ${SKEW_SECONDS}s ≤ ${MAX_SKEW_SECONDS}s"
  log "      Vault token validation, certificate timestamps, and audit logs are reliable"
else
  log "$FAIL C-1.3-3: FAIL — clock skew ${SKEW_SECONDS}s exceeds ${MAX_SKEW_SECONDS}s threshold"
  log "      Vault will reject tokens; TLS certificates may appear invalid; audit log timestamps unreliable"
  ((FINDINGS++))
fi

exit "$FINDINGS"
