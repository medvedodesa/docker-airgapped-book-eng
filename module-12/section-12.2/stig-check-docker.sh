#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT="stig-docker-$(hostname)-$(date +%Y%m%d).txt"
CAT1=0; CAT2=0; CAT3=0

log()  { echo -e "$1" | tee -a "$REPORT"; }
cat1() { log "${RED}[CAT I  FAIL]${NC} $1 ($2)"; ((CAT1++)); }
cat2() { log "${YELLOW}[CAT II FAIL]${NC} $1 ($2)"; ((CAT2++)); }
cat3() { log "${YELLOW}[CAT III WARN]${NC} $1 ($2)"; ((CAT3++)); }
pass() { log "$PASS $1 ($2)"; }

{
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║         Docker CE STIG Automated Check                       ║"
  echo "║         Reference: DISA STIG for Docker Enterprise 2.x       ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
  echo "Host:      $(hostname)"
  echo "Date:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Docker:    $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 'N/A')"
} | tee "$REPORT"
log ""

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || {
  log "${RED}[ERROR]${NC} Docker not available — cannot run STIG checks"
  exit 1
}

# ─── CAT I Items (High Severity — critical security failures) ───────────────

log "═══ CAT I (High Severity) ==="

# STIG-DOCKER-010: Docker daemon TCP socket not exposed
if ss -tlnp 2>/dev/null | grep -qE ":2375|:2376"; then
  cat1 "Docker TCP API exposed on network port 2375/2376" "STIG-DOCKER-010"
else
  pass "Docker TCP socket: not exposed" "STIG-DOCKER-010"
fi

# STIG-DOCKER-020: docker.sock not world-writable
SOCK_PERM=$(stat -c "%a" /var/run/docker.sock 2>/dev/null || echo "000")
if [[ "$SOCK_PERM" =~ [2367] ]]; then  # world-writable bit
  cat1 "docker.sock is world-writable (perms: $SOCK_PERM)" "STIG-DOCKER-020"
else
  pass "docker.sock permissions: $SOCK_PERM" "STIG-DOCKER-020"
fi

# STIG-DOCKER-030: Privileged containers running
PRIV_CONTAINERS=$(docker ps -q 2>/dev/null | \
  xargs -r docker inspect --format '{{.Name}} {{.HostConfig.Privileged}}' 2>/dev/null | \
  grep "true" || true)
if [ -n "$PRIV_CONTAINERS" ]; then
  cat1 "Privileged containers running: $PRIV_CONTAINERS" "STIG-DOCKER-030"
else
  pass "No privileged containers" "STIG-DOCKER-030"
fi

# STIG-DOCKER-040: Docker socket mounted in containers
SOCK_MOUNTS=$(docker ps -q 2>/dev/null | \
  xargs -r docker inspect --format '{{.Name}}: {{.HostConfig.Binds}}' 2>/dev/null | \
  grep "docker.sock" || true)
if [ -n "$SOCK_MOUNTS" ]; then
  cat1 "docker.sock mounted in container(s): $SOCK_MOUNTS" "STIG-DOCKER-040"
else
  pass "docker.sock not mounted in containers" "STIG-DOCKER-040"
fi

log ""
log "═══ CAT II (Medium Severity) ==="

# STIG-DOCKER-110: Seccomp profile configured
SECCOMP_STATUS=$(docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -o "seccomp" || true)
if [ -n "$SECCOMP_STATUS" ]; then
  pass "Seccomp: enabled in Docker daemon" "STIG-DOCKER-110"
else
  cat2 "Seccomp: not reported by Docker daemon" "STIG-DOCKER-110"
fi

# Check containers with unconfined seccomp
UNCONFINED=$(docker ps -q 2>/dev/null | \
  xargs -r docker inspect --format '{{.Name}} {{.HostConfig.SecurityOpt}}' 2>/dev/null | \
  grep "seccomp=unconfined" || true)
if [ -n "$UNCONFINED" ]; then
  cat2 "Containers with seccomp=unconfined: $UNCONFINED" "STIG-DOCKER-111"
else
  pass "No containers with seccomp=unconfined" "STIG-DOCKER-111"
fi

# STIG-DOCKER-120: AppArmor / SELinux enabled
if command -v getenforce &>/dev/null; then
  SELINUX=$(getenforce 2>/dev/null)
  if [ "$SELINUX" = "Enforcing" ]; then
    pass "SELinux: Enforcing" "STIG-DOCKER-120"
  elif [ "$SELINUX" = "Permissive" ]; then
    cat2 "SELinux: Permissive (must be Enforcing)" "STIG-DOCKER-120"
  else
    cat2 "SELinux: $SELINUX" "STIG-DOCKER-120"
  fi
  # Docker SELinux integration
  if docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q "selinux"; then
    pass "Docker SELinux integration: active" "STIG-DOCKER-121"
  else
    cat2 "Docker SELinux integration: not active (add --selinux-enabled to daemon.json)" "STIG-DOCKER-121"
  fi
elif command -v apparmor_status &>/dev/null; then
  if apparmor_status --enabled &>/dev/null 2>&1; then
    pass "AppArmor: enabled" "STIG-DOCKER-120"
  else
    cat2 "AppArmor: not enabled" "STIG-DOCKER-120"
  fi
fi

# STIG-DOCKER-130: Audit logging for Docker binaries
DOCKER_AUDIT=$(auditctl -l 2>/dev/null | grep -c "docker\|containerd\|runc" || echo "0")
if [ "$DOCKER_AUDIT" -gt 0 ]; then
  pass "Audit rules: $DOCKER_AUDIT Docker-related rules active" "STIG-DOCKER-130"
else
  cat2 "No auditd rules for Docker binaries — run configure-auditd-docker.sh" "STIG-DOCKER-130"
fi

# STIG-DOCKER-140: Live restore enabled
LIVE_RESTORE=$(docker info --format '{{.LiveRestoreEnabled}}' 2>/dev/null || echo "false")
if [ "$LIVE_RESTORE" = "true" ]; then
  pass "live-restore: enabled" "STIG-DOCKER-140"
else
  cat2 "live-restore: not enabled — containers stop on daemon restart" "STIG-DOCKER-140"
fi

# STIG-DOCKER-150: Content trust
CT=$(docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -o "content-trust" || true)
if [ -n "${DOCKER_CONTENT_TRUST:-}" ] && [ "${DOCKER_CONTENT_TRUST:-0}" = "1" ]; then
  pass "DOCKER_CONTENT_TRUST: enabled" "STIG-DOCKER-150"
else
  cat2 "DOCKER_CONTENT_TRUST: not set — image signing not enforced at daemon level" "STIG-DOCKER-150"
fi

log ""
log "═══ CAT III (Low Severity) ==="

# STIG-DOCKER-210: Logging driver configured
LOG_DRIVER=$(docker info --format '{{.LoggingDriver}}' 2>/dev/null || echo "unknown")
if [ "$LOG_DRIVER" != "none" ] && [ "$LOG_DRIVER" != "unknown" ]; then
  pass "Logging driver: $LOG_DRIVER" "STIG-DOCKER-210"
else
  cat3 "Logging driver: $LOG_DRIVER — configure json-file or remote logging" "STIG-DOCKER-210"
fi

# STIG-DOCKER-220: User namespace remapping
USERNS=$(docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -o "userns" || true)
if [ -n "$USERNS" ]; then
  pass "User namespace remapping: active" "STIG-DOCKER-220"
else
  cat3 "User namespace remapping: not configured" "STIG-DOCKER-220"
fi

# STIG-DOCKER-230: No insecure registries
INSECURE=$(python3 -c "
import json
d=json.load(open('/etc/docker/daemon.json'))
print(d.get('insecure-registries',[]))
" 2>/dev/null || echo "[]")
if [ "$INSECURE" = "[]" ] || [ -z "$INSECURE" ]; then
  pass "insecure-registries: not configured" "STIG-DOCKER-230"
else
  cat2 "insecure-registries configured: $INSECURE" "STIG-DOCKER-230"
fi

log ""
log "═══════════════════════════════════════════════════════════"
log "STIG Check Summary — $(hostname) — $(date +%Y-%m-%d)"
log "═══════════════════════════════════════════════════════════"
log "  CAT I   (High):   $CAT1 findings"
log "  CAT II  (Medium): $CAT2 findings"
log "  CAT III (Low):    $CAT3 findings"
log "  Total findings:   $(( CAT1 + CAT2 + CAT3 ))"
log ""
log "Report: $REPORT"
log "Open findings require POA&M entries. CAT I must be remediated before ATO."

[ "$CAT1" -gt 0 ] && exit 2
[ "$CAT2" -gt 0 ] && exit 1
exit 0
