#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HOSTS_FILE="${1:-hosts.txt}"
BUNDLE_DIR="${2:-./docker-update-bundle}"
SSH_USER="${SSH_USER:-root}"
SSH_OPTS="-o StrictHostKeyChecking=no -o ConnectTimeout=10 -o BatchMode=yes"
LOG_FILE="update-docker-$(date +%Y%m%d%H%M%S).log"
DRAIN_WAIT="${DRAIN_WAIT:-30}"

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }
warn() { echo -e "${YELLOW}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }

[ ! -f "$HOSTS_FILE" ] && { fail "Hosts file not found: $HOSTS_FILE"; exit 1; }
[ ! -d "$BUNDLE_DIR" ] && { fail "Bundle dir not found: $BUNDLE_DIR"; exit 1; }

log "=== Rolling Docker Update ==="
log "Hosts file: $HOSTS_FILE"
log "Bundle:     $BUNDLE_DIR"
log "Log:        $LOG_FILE"

remote() {
  ssh $SSH_OPTS "$SSH_USER@$1" "$2" 2>&1
}

copy_bundle() {
  scp $SSH_OPTS -r "$BUNDLE_DIR" "$SSH_USER@$1:/tmp/docker-update-bundle/" 2>&1
}

update_host() {
  local host="$1"
  log "--- Updating $host ---"

  # Verify connectivity
  if ! remote "$host" "echo ok" &>/dev/null 2>&1; then
    fail "FAIL: Cannot SSH to $host — skipping"
    return 1
  fi
  log "[$host] SSH: OK"

  # Record current version
  OLD_VER=$(remote "$host" "docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown")
  log "[$host] Current version: $OLD_VER"

  # Get running containers
  RUNNING=$(remote "$host" "docker ps -q | wc -l")
  log "[$host] Running containers: $RUNNING"

  # Mark containers to not restart (so they can drain)
  if [ "$RUNNING" -gt 0 ]; then
    log "[$host] Setting containers to restart=no for drain..."
    remote "$host" "docker ps -q | xargs -r docker update --restart=no" || warn "[$host] Could not update restart policy"
    log "[$host] Waiting ${DRAIN_WAIT}s for workload drain..."
    sleep "$DRAIN_WAIT"
  fi

  # Copy bundle
  log "[$host] Transferring update bundle..."
  remote "$host" "rm -rf /tmp/docker-update-bundle && mkdir -p /tmp/docker-update-bundle"
  scp $SSH_OPTS -r "$BUNDLE_DIR/." "$SSH_USER@$host:/tmp/docker-update-bundle/" 2>&1 | \
    tee -a "$LOG_FILE"

  # Verify bundle on remote
  log "[$host] Verifying bundle integrity..."
  VERIFY_RESULT=$(remote "$host" "cd /tmp/docker-update-bundle && sha256sum --check SHA256SUMS --quiet 2>&1 && echo PASS || echo FAIL")
  if [ "$VERIFY_RESULT" != "PASS" ]; then
    fail "[$host] Bundle integrity check FAILED — aborting this host"
    return 1
  fi
  log "[$host] Bundle integrity: OK"

  # Determine package type
  PKG_TYPE=$(remote "$host" "ls /tmp/docker-update-bundle/*.rpm &>/dev/null && echo rpm || echo deb")

  # Install in correct order
  INSTALL_ORDER=("containerd.io" "docker-ce-cli" "docker-ce" "docker-buildx-plugin" "docker-compose-plugin")
  for pkg_prefix in "${INSTALL_ORDER[@]}"; do
    PKG=$(remote "$host" "find /tmp/docker-update-bundle -name '${pkg_prefix}*.${PKG_TYPE}' ! -name '*.src.rpm' | sort -V | tail -1")
    [ -z "$PKG" ] && continue

    log "[$host] Installing: $(basename "$PKG")"
    if [ "$PKG_TYPE" = "rpm" ]; then
      remote "$host" "rpm -Uvh --nodeps $PKG 2>&1 | tail -3" | tee -a "$LOG_FILE"
    else
      remote "$host" "dpkg -i $PKG 2>&1 | tail -3" | tee -a "$LOG_FILE"
    fi
  done

  # Restart Docker
  log "[$host] Restarting Docker daemon..."
  remote "$host" "systemctl daemon-reload && systemctl restart docker"

  # Wait for daemon
  RETRIES=15
  while [ "$RETRIES" -gt 0 ]; do
    if remote "$host" "docker info &>/dev/null 2>&1" 2>/dev/null; then
      break
    fi
    sleep 3; ((RETRIES--))
  done

  if [ "$RETRIES" -eq 0 ]; then
    fail "[$host] Docker daemon failed to start after update — STOPPING ROLLOUT"
    return 1
  fi

  # Post-update verification
  NEW_VER=$(remote "$host" "docker version --format '{{.Server.Version}}'")
  log "[$host] Updated version: $NEW_VER"

  # Run test
  CONTAINERS_AFTER=$(remote "$host" "docker ps -q | wc -l")
  log "[$host] Running containers after update: $CONTAINERS_AFTER"

  echo -e "${GREEN}[PASS]${NC} [$host] Updated: $OLD_VER → $NEW_VER" | tee -a "$LOG_FILE"
  remote "$host" "rm -rf /tmp/docker-update-bundle"
  return 0
}

HOSTS_TOTAL=0; HOSTS_OK=0; HOSTS_FAILED=0

while IFS= read -r host; do
  host="${host%%#*}"; host="${host// /}"
  [ -z "$host" ] && continue
  ((HOSTS_TOTAL++))

  if update_host "$host"; then
    ((HOSTS_OK++))
  else
    ((HOSTS_FAILED++))
    fail "STOPPING: host $host failed — manual intervention required before continuing"
    fail "Rollback: install previous version packages in same order on $host"
    break
  fi
done < "$HOSTS_FILE"

echo ""
log "=== Rolling Update Summary ==="
log "Total: $HOSTS_TOTAL | Updated: $HOSTS_OK | Failed: $HOSTS_FAILED"
[ "$HOSTS_FAILED" -gt 0 ] && exit 1 || exit 0
