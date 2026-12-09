#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

DAEMON_JSON="${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
FINDINGS=0; WARNINGS=0

log() { echo -e "$1"; }

get_json() {
  # Extract value from daemon.json using python3 (available on RHEL 8/9 and Ubuntu)
  python3 -c "
import json, sys
try:
  d=json.load(open('$DAEMON_JSON'))
  keys='$1'.split('.')
  v=d
  for k in keys:
    v=v[k]
  print(v)
except (KeyError, TypeError):
  print('')
except Exception as e:
  print('', file=sys.stderr)
" 2>/dev/null || echo ""
}

json_has_key() {
  python3 -c "
import json
try:
  d=json.load(open('$DAEMON_JSON'))
  print('yes' if '$1' in d else 'no')
except:
  print('no')
" 2>/dev/null || echo "no"
}

log "=== Docker Daemon Configuration Audit ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Config: $DAEMON_JSON"
log ""

if [ ! -f "$DAEMON_JSON" ]; then
  log "$FAIL daemon.json not found at $DAEMON_JSON — Docker is running with all defaults"
  log "     Create /etc/docker/daemon.json with required parameters"
  exit 1
fi

# Validate JSON syntax
if ! python3 -c "import json; json.load(open('$DAEMON_JSON'))" 2>/dev/null; then
  log "$FAIL daemon.json has invalid JSON syntax — daemon may fail to start"
  exit 1
fi

# Check 1: Log driver
log "--- Check 1: Log Driver ---"
LOG_DRIVER=$(get_json "log-driver")
if [ -n "$LOG_DRIVER" ]; then
  log "$PASS log-driver: $LOG_DRIVER"
  LOG_MAX=$(get_json "log-opts.max-size")
  if [ -n "$LOG_MAX" ]; then
    log "$PASS log-opts.max-size: $LOG_MAX"
  else
    log "$WARN log-opts.max-size not set — containers may fill disk with logs"
    ((WARNINGS++))
  fi
else
  log "$WARN log-driver not set — defaulting to 'json-file' with no size limits"
  ((WARNINGS++))
fi

# Check 2: Storage driver
log ""
log "--- Check 2: Storage Driver ---"
STORAGE=$(get_json "storage-driver")
if [ "$STORAGE" = "overlay2" ]; then
  log "$PASS storage-driver: overlay2"
elif [ -n "$STORAGE" ]; then
  log "$FAIL storage-driver: $STORAGE (overlay2 required)"
  ((FINDINGS++))
else
  ACTUAL_DRIVER=$(docker info --format '{{.Driver}}' 2>/dev/null || echo "unknown")
  if [ "$ACTUAL_DRIVER" = "overlay2" ]; then
    log "$WARN storage-driver not explicitly set in daemon.json (running as $ACTUAL_DRIVER)"
    ((WARNINGS++))
  else
    log "$FAIL storage-driver not set and running as: $ACTUAL_DRIVER"
    ((FINDINGS++))
  fi
fi

# Check 3: insecure-registries — security critical
log ""
log "--- Check 3: insecure-registries (Security Critical) ---"
INSECURE=$(python3 -c "
import json
d=json.load(open('$DAEMON_JSON'))
regs=d.get('insecure-registries',[])
print('\n'.join(regs) if regs else '')
" 2>/dev/null || echo "")
if [ -n "$INSECURE" ]; then
  log "$FAIL FINDING: insecure-registries configured (unencrypted HTTP registries):"
  echo "$INSECURE"
  log "     REMOVE insecure-registries. Configure Harbor with valid TLS certificate."
  ((FINDINGS++))
else
  log "$PASS insecure-registries: not configured"
fi

# Check 4: live-restore
log ""
log "--- Check 4: live-restore ---"
LIVE_RESTORE=$(get_json "live-restore")
if [ "$LIVE_RESTORE" = "True" ] || [ "$LIVE_RESTORE" = "true" ]; then
  log "$PASS live-restore: enabled (containers survive daemon restart)"
else
  log "$WARN live-restore: not set — all containers stop on daemon restart/update"
  ((WARNINGS++))
fi

# Check 5: IP address configuration
log ""
log "--- Check 5: IP Configuration ---"
BIP=$(get_json "bip")
if [ -n "$BIP" ]; then
  log "$PASS bip: $BIP (explicit bridge IP configured)"
else
  log "$WARN bip: not set — default 172.17.0.0/16 may conflict with corporate addressing"
  ((WARNINGS++))
fi

POOLS=$(json_has_key "default-address-pools")
if [ "$POOLS" = "yes" ]; then
  log "$PASS default-address-pools: configured"
else
  log "$WARN default-address-pools: not set — verify no IP range conflicts"
  ((WARNINGS++))
fi

# Check 6: userns-remap
log ""
log "--- Check 6: User Namespace Remapping ---"
USERNS=$(get_json "userns-remap")
if [ -n "$USERNS" ]; then
  log "$PASS userns-remap: $USERNS"
else
  log "$WARN userns-remap: not configured — containers run as root on host"
  ((WARNINGS++))
fi

log ""
log "=== Summary ==="
log "FAIL (findings): $FINDINGS | WARN: $WARNINGS"
if [ "$FINDINGS" -gt 0 ]; then
  log "$FAIL $FINDINGS security finding(s) — must be corrected before production"
  exit 1
elif [ "$WARNINGS" -gt 0 ]; then
  log "$WARN Configuration warnings — review before production deployment"
  exit 0
else
  log "$PASS daemon.json configuration audit passed"
  exit 0
fi
