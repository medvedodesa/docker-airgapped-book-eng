#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT="security-audit-$(hostname)-$(date +%Y%m%d).txt"
FINDINGS=0; WARNINGS=0

log() { echo -e "$1" | tee -a "$REPORT"; }
pass() { log "$PASS $1"; }
fail() { log "$FAIL $1"; ((FINDINGS++)); }
warn() { log "$WARN $1"; ((WARNINGS++)); }

log "=== Host and Docker Daemon Security Audit ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Check 1: Docker socket exposure
log "--- Check 1: Docker Socket Exposure ---"
SOCK_PERMS=$(stat -c "%a %U:%G" /var/run/docker.sock 2>/dev/null || echo "not found")
if [ "$SOCK_PERMS" = "not found" ]; then
  warn "docker.sock not found — daemon not running"
elif echo "$SOCK_PERMS" | grep -qE "^660 root:docker$|^660 root:root$"; then
  pass "docker.sock permissions: $SOCK_PERMS"
else
  fail "docker.sock permissions: $SOCK_PERMS (expected 660 root:docker)"
fi

# Check for TCP Docker API exposure
if ss -tlnp 2>/dev/null | grep -q ":2375\|:2376"; then
  fail "Docker TCP API exposed (port 2375/2376 listening) — critical risk"
else
  pass "Docker TCP API: not exposed"
fi

# Check 2: Privileged containers
log ""
log "--- Check 2: Privileged Containers ---"
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  PRIVILEGED=$(docker ps -q 2>/dev/null | xargs -r docker inspect \
    --format '{{.Name}} privileged={{.HostConfig.Privileged}}' 2>/dev/null | \
    grep "privileged=true" || true)
  if [ -n "$PRIVILEGED" ]; then
    fail "Privileged containers detected:"
    echo "$PRIVILEGED" | tee -a "$REPORT"
  else
    pass "No privileged containers running"
  fi
fi

# Check 3: Sensitive host path mounts
log ""
log "--- Check 3: Sensitive Host Mounts ---"
SENSITIVE_PATHS=("/etc" "/var/lib/docker" "/proc" "/sys" "/run" "/var/run/docker.sock")
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  CONTAINERS=$(docker ps -q 2>/dev/null || echo "")
  DANGEROUS_MOUNTS=0
  for cid in $CONTAINERS; do
    for path in "${SENSITIVE_PATHS[@]}"; do
      if docker inspect "$cid" --format '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' 2>/dev/null | \
        grep -q "^${path}$\|^${path}/"; then
        NAME=$(docker inspect "$cid" --format '{{.Name}}' 2>/dev/null || echo "$cid")
        fail "Container $NAME has $path mounted from host"
        ((DANGEROUS_MOUNTS++))
      fi
    done
  done
  [ "$DANGEROUS_MOUNTS" -eq 0 ] && pass "No sensitive host paths mounted in containers"
fi

# Check 4: SELinux / AppArmor
log ""
log "--- Check 4: Mandatory Access Control ---"
if command -v getenforce &>/dev/null; then
  SELINUX=$(getenforce 2>/dev/null)
  [ "$SELINUX" = "Enforcing" ] && pass "SELinux: Enforcing" || fail "SELinux: $SELINUX"

  # Check Docker uses SELinux
  if docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q "selinux"; then
    pass "Docker SELinux integration: enabled"
  else
    warn "Docker daemon not reporting SELinux integration"
  fi
elif command -v apparmor_status &>/dev/null; then
  AA_STATUS=$(apparmor_status 2>/dev/null | grep "apparmor module is loaded" || echo "")
  [ -n "$AA_STATUS" ] && pass "AppArmor: loaded" || warn "AppArmor: not loaded"
else
  warn "Neither SELinux nor AppArmor detected"
fi

# Check 5: docker group membership
log ""
log "--- Check 5: docker Group Members ---"
DOCKER_MEMBERS=$(getent group docker 2>/dev/null | cut -d: -f4 | tr ',' '\n' | grep -v "^$" || echo "")
if [ -n "$DOCKER_MEMBERS" ]; then
  log "docker group members:"
  while IFS= read -r member; do
    if id "$member" &>/dev/null 2>&1; then
      UID_VAL=$(id -u "$member" 2>/dev/null || echo "")
      if [ "${UID_VAL:-0}" -ge 1000 ]; then
        warn "  $member (UID $UID_VAL) in docker group — equivalent to root access"
      else
        pass "  $member (UID $UID_VAL) in docker group — service account, review"
      fi
    fi
  done <<< "$DOCKER_MEMBERS"
fi

# Check 6: daemon.json security parameters
log ""
log "--- Check 6: daemon.json Security Parameters ---"
if [ -f /etc/docker/daemon.json ]; then
  INSECURE=$(python3 -c "
import json
d=json.load(open('/etc/docker/daemon.json'))
print(d.get('insecure-registries', []))
" 2>/dev/null || echo "[]")
  if [ "$INSECURE" != "[]" ] && [ "$INSECURE" != "" ]; then
    fail "insecure-registries configured: $INSECURE"
  else
    pass "insecure-registries: not configured"
  fi
else
  warn "/etc/docker/daemon.json not found"
fi

log ""
log "=== Summary ==="
log "FINDINGS: $FINDINGS | WARNINGS: $WARNINGS"
log "Report: $REPORT"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
