#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

NEW_CONFIG="${1:-./daemon.json}"
DAEMON_JSON="/etc/docker/daemon.json"
BACKUP_DIR="/etc/docker/backups"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -f "$NEW_CONFIG" ] && fail "New config not found: $NEW_CONFIG"

log "=== Apply Docker Daemon Configuration ==="
log "New config: $NEW_CONFIG"

# Validate JSON syntax
log "Validating JSON syntax..."
python3 -c "import json; json.load(open('$NEW_CONFIG'))" 2>/dev/null || \
  fail "Invalid JSON in $NEW_CONFIG"
log "JSON syntax: OK"

# Validate with dockerd --validate
log "Validating with dockerd..."
if dockerd --validate --config-file "$NEW_CONFIG" &>/dev/null 2>&1; then
  log "dockerd --validate: OK"
else
  VALIDATE_OUTPUT=$(dockerd --validate --config-file "$NEW_CONFIG" 2>&1 || true)
  fail "dockerd --validate failed:\n$VALIDATE_OUTPUT"
fi

# Check for running containers before restart
RUNNING_CONTAINERS=$(docker ps -q 2>/dev/null | wc -l || echo "0")
if [ "$RUNNING_CONTAINERS" -gt 0 ]; then
  LIVE_RESTORE=$(python3 -c "
import json
d=json.load(open('$NEW_CONFIG'))
print(d.get('live-restore', False))
" 2>/dev/null || echo "False")
  if [ "$LIVE_RESTORE" != "True" ] && [ "$LIVE_RESTORE" != "true" ]; then
    warn "$RUNNING_CONTAINERS container(s) running — live-restore not set, they will stop during restart"
    warn "Set live-restore: true in daemon.json to allow zero-downtime config changes"
  else
    log "live-restore: enabled — containers will survive daemon restart"
  fi
fi

# Backup existing config
mkdir -p "$BACKUP_DIR"
if [ -f "$DAEMON_JSON" ]; then
  BACKUP_FILE="$BACKUP_DIR/daemon.json.$(date +%Y%m%d%H%M%S)"
  cp "$DAEMON_JSON" "$BACKUP_FILE"
  log "Backed up existing config to: $BACKUP_FILE"
fi

# Apply new config
log "Applying new configuration..."
cp "$NEW_CONFIG" "$DAEMON_JSON"
chmod 600 "$DAEMON_JSON"

# Restart Docker
log "Reloading systemd and restarting Docker..."
systemctl daemon-reload
systemctl restart docker

# Wait for daemon
RETRIES=15
while ! docker info &>/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
  sleep 2; ((RETRIES--))
done
[ "$RETRIES" -eq 0 ] && fail "Docker daemon did not recover after restart — check: journalctl -u docker"

log "Docker daemon restarted successfully"

# Post-restart verification
log ""
log "=== Post-Restart Verification ==="
STORAGE=$(docker info --format '{{.Driver}}' 2>/dev/null || echo "unknown")
log "Storage driver: $STORAGE"

LIVE=$(python3 -c "import json; d=json.load(open('$DAEMON_JSON')); print(d.get('live-restore','not set'))" 2>/dev/null || echo "not set")
log "live-restore:   $LIVE"

INSECURE=$(python3 -c "
import json
d=json.load(open('$DAEMON_JSON'))
regs=d.get('insecure-registries',[])
print(regs if regs else 'none')
" 2>/dev/null || echo "check failed")
if [ "$INSECURE" != "none" ] && [ "$INSECURE" != "[]" ]; then
  echo -e "${RED}[FINDING]${NC} insecure-registries still configured: $INSECURE"
else
  echo -e "${GREEN}[PASS]${NC} insecure-registries: none"
fi

echo -e "${GREEN}[PASS]${NC} Configuration applied successfully"
log "Run check-daemon-config.sh to verify all parameters"
