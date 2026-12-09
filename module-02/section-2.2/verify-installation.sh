#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

MANIFEST="${VERSIONS_MANIFEST:-./versions-manifest.txt}"
LOG_FILE="verify-install-$(hostname)-$(date +%Y%m%d).txt"
FAILURES=0; WARNINGS=0

log() { echo -e "$1" | tee -a "$LOG_FILE"; }
pass() { log "$PASS $1"; }
fail() { log "$FAIL $1"; ((FAILURES++)); }
warn() { log "$WARN $1"; ((WARNINGS++)); }

log "=== Docker Installation Verification ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Section 1: Component versions
log "--- Component Versions ---"
if command -v docker &>/dev/null; then
  DOCKER_VER=$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo "unavailable")
  pass "docker-ce: $DOCKER_VER"
else
  fail "docker-ce: not installed or daemon not running"
fi

if command -v containerd &>/dev/null; then
  CONTAINERD_VER=$(containerd --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || echo "unavailable")
  pass "containerd.io: $CONTAINERD_VER"
else
  fail "containerd.io: not found"
fi

if command -v runc &>/dev/null; then
  RUNC_VER=$(runc --version 2>/dev/null | grep "runc version" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || echo "unavailable")
  pass "runc: $RUNC_VER"
else
  warn "runc: not found in PATH (may be bundled with containerd)"
fi

# Cross-check against manifest
if [ -f "$MANIFEST" ]; then
  log ""
  log "--- Version Manifest Comparison ---"
  MANIFEST_DOCKER=$(grep "docker-ce installed:" "$MANIFEST" 2>/dev/null | awk '{print $NF}' || true)
  if [ -n "$MANIFEST_DOCKER" ] && [ "${DOCKER_VER:-}" != "$MANIFEST_DOCKER" ]; then
    fail "docker-ce version mismatch: installed=$DOCKER_VER, manifest=$MANIFEST_DOCKER"
  elif [ -n "$MANIFEST_DOCKER" ]; then
    pass "docker-ce version matches manifest: $DOCKER_VER"
  else
    warn "versions-manifest.txt exists but no installed version recorded"
  fi
fi

# Section 2: Storage driver
log ""
log "--- Storage Driver ---"
if docker info &>/dev/null 2>&1; then
  STORAGE_DRIVER=$(docker info --format '{{.Driver}}' 2>/dev/null || echo "unknown")
  ROOT_DIR=$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || echo "unknown")
  if [ "$STORAGE_DRIVER" = "overlay2" ]; then
    pass "Storage driver: overlay2 (recommended)"
  elif [ "$STORAGE_DRIVER" = "devicemapper" ]; then
    fail "Storage driver: devicemapper — deprecated, use overlay2"
  else
    warn "Storage driver: $STORAGE_DRIVER — verify suitability for production"
  fi
  log "  Docker root: $ROOT_DIR"
  ROOT_MOUNT=$(df -T "$ROOT_DIR" 2>/dev/null | awk 'NR==2 {print $1, $2}' || echo "unknown")
  log "  Root mount:  $ROOT_MOUNT"
fi

# Section 3: SELinux / AppArmor
log ""
log "--- Security Module ---"
if command -v getenforce &>/dev/null; then
  SELINUX=$(getenforce 2>/dev/null || echo "unknown")
  if [ "$SELINUX" = "Enforcing" ]; then
    pass "SELinux: Enforcing"
  else
    warn "SELinux: $SELINUX (should be Enforcing on RHEL)"
  fi
  SELINUX_DOCKER=$(docker info --format '{{.SecurityOptions}}' 2>/dev/null || echo "")
  if echo "$SELINUX_DOCKER" | grep -q "selinux"; then
    pass "Docker SELinux integration: enabled"
  else
    warn "Docker SELinux integration: not reported in docker info"
  fi
elif command -v aa-status &>/dev/null; then
  if aa-status --enabled &>/dev/null 2>&1; then
    pass "AppArmor: enabled"
  else
    warn "AppArmor: not enforcing"
  fi
fi

# Section 4: Docker socket permissions
log ""
log "--- Docker Socket ---"
SOCK_PERMS=$(stat -c "%a %G" /var/run/docker.sock 2>/dev/null || echo "not found")
if echo "$SOCK_PERMS" | grep -qE "^660 docker$"; then
  pass "docker.sock: 660 docker (correct)"
elif [ -S /var/run/docker.sock ]; then
  warn "docker.sock: $SOCK_PERMS (expected 660 docker)"
else
  warn "docker.sock: not found — daemon may not be running"
fi

# Section 5: Test container
log ""
log "--- Test Container ---"
if docker info &>/dev/null 2>&1; then
  if docker run --rm --pull never alpine:latest echo "ok" &>/dev/null 2>&1 || \
     docker run --rm alpine echo "ok" &>/dev/null 2>&1; then
    pass "Test container: ran successfully"
  else
    warn "Test container: could not run (alpine image may not be available)"
  fi
fi

# Summary
log ""
log "=== Verification Summary ==="
log "FAIL: $FAILURES | WARN: $WARNINGS"
log "Report saved: $LOG_FILE"

if [ "$FAILURES" -eq 0 ]; then
  log "$PASS C-2.2-3: Installation verified successfully"
  exit 0
else
  log "$FAIL C-2.2-3: $FAILURES verification failure(s)"
  exit 1
fi
