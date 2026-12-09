#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT="infrastructure-assessment-$(date +%Y%m%d).txt"
FAIL_COUNT=0; WARN_COUNT=0

log() { echo -e "$1" | tee -a "$REPORT"; }
pass() { log "$PASS $1"; }
fail() { log "$FAIL $1"; ((FAIL_COUNT++)); }
warn() { log "$WARN $1"; ((WARN_COUNT++)); }

log "=== Infrastructure Readiness Assessment ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "OS: $(cat /etc/os-release | grep PRETTY_NAME | cut -d= -f2 | tr -d '"')"
log ""

# RAM
log "--- Memory ---"
RAM_KB=$(grep MemTotal /proc/meminfo | awk '{print $2}')
RAM_GB=$((RAM_KB / 1024 / 1024))
if [ "$RAM_GB" -ge 32 ]; then
  pass "RAM: ${RAM_GB}GB (≥32GB — meets Harbor+Vault production requirement)"
elif [ "$RAM_GB" -ge 16 ]; then
  warn "RAM: ${RAM_GB}GB (meets minimum 16GB, but 32GB recommended for production)"
elif [ "$RAM_GB" -ge 8 ]; then
  warn "RAM: ${RAM_GB}GB (meets Harbor minimum 8GB, insufficient for full stack)"
else
  fail "RAM: ${RAM_GB}GB — below 8GB Harbor minimum"
fi

# CPU
log ""
log "--- CPU ---"
CPU_CORES=$(nproc)
if [ "$CPU_CORES" -ge 4 ]; then
  pass "CPU: $CPU_CORES cores (≥4 required)"
elif [ "$CPU_CORES" -ge 2 ]; then
  warn "CPU: $CPU_CORES cores (minimum 2, 4+ recommended)"
else
  fail "CPU: $CPU_CORES core(s) — insufficient"
fi

# Disk space
log ""
log "--- Disk Space ---"
DATA_AVAIL_GB=$(df -BG /var/lib 2>/dev/null | awk 'NR==2 {gsub("G",""); print $4}' || echo "0")
ROOT_AVAIL_GB=$(df -BG / | awk 'NR==2 {gsub("G",""); print $4}')
if [ "${DATA_AVAIL_GB:-0}" -ge 200 ]; then
  pass "Data disk: ${DATA_AVAIL_GB}GB free (≥200GB for Harbor blobs)"
elif [ "${DATA_AVAIL_GB:-0}" -ge 100 ]; then
  warn "Data disk: ${DATA_AVAIL_GB}GB free (100GB minimum, 200GB+ recommended)"
else
  fail "Data disk: ${DATA_AVAIL_GB}GB free — insufficient for Harbor blob storage"
fi
if [ "$ROOT_AVAIL_GB" -ge 20 ]; then
  pass "Root disk: ${ROOT_AVAIL_GB}GB free"
else
  warn "Root disk: ${ROOT_AVAIL_GB}GB free (20GB minimum recommended)"
fi

# OS version
log ""
log "--- Operating System ---"
if [ -f /etc/redhat-release ]; then
  OS_VER=$(cat /etc/redhat-release)
  if echo "$OS_VER" | grep -qiE "release [89]"; then
    pass "OS: $OS_VER (RHEL 8/9 — supported)"
  else
    warn "OS: $OS_VER — verify DISA STIG availability for this version"
  fi
elif [ -f /etc/debian_version ]; then
  UBUNTU_VER=$(. /etc/os-release && echo "$VERSION_ID")
  if [[ "$UBUNTU_VER" =~ ^(20|22|24)\. ]]; then
    pass "OS: Ubuntu $UBUNTU_VER (supported)"
  else
    warn "OS: Ubuntu $UBUNTU_VER — verify support status"
  fi
else
  warn "OS: unknown distribution — verify against supported list"
fi

# Docker
log ""
log "--- Docker Engine ---"
if command -v docker &>/dev/null; then
  DOCKER_VER=$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo "unknown")
  pass "Docker installed: $DOCKER_VER"
  if systemctl is-active --quiet docker 2>/dev/null; then
    pass "Docker service: active"
  else
    warn "Docker service: not running"
  fi
else
  warn "Docker not installed — required before Harbor deployment"
fi

# NTP
log ""
log "--- Time Synchronization ---"
if command -v chronyc &>/dev/null; then
  SKEW=$(chronyc tracking 2>/dev/null | grep "System time" | awk '{print $4}' || echo "999")
  SKEW_INT=${SKEW%.*}
  if [ "${SKEW_INT:-999}" -le 1 ]; then
    pass "NTP (chrony): skew ${SKEW}s — within 1s requirement"
  else
    fail "NTP (chrony): skew ${SKEW}s — exceeds 1s requirement (C-1.3-3)"
  fi
elif timedatectl status 2>/dev/null | grep -q "synchronized: yes"; then
  pass "NTP: system clock synchronized (timedatectl)"
else
  fail "NTP: time not synchronized — required for Vault token validation"
fi

# Hostname
log ""
log "--- Hostname and DNS ---"
HOSTNAME=$(hostname -f 2>/dev/null || hostname)
if echo "$HOSTNAME" | grep -q "\."; then
  pass "Hostname: $HOSTNAME (FQDN configured)"
else
  warn "Hostname: $HOSTNAME — FQDN not set (required for TLS certificates)"
fi

# Separation of Harbor and Vault
log ""
log "--- Component Separation ---"
log "$WARN Manual check required: Harbor and Vault must NOT be on the same host"
log "      Harbor host: $(hostname)"
log "      Verify Vault is deployed on a separate server (C-1.2-2)"

# Required ports
log ""
log "--- Required Ports Availability ---"
for port in 80 443 4443; do
  if ss -tlnp 2>/dev/null | grep -q ":$port "; then
    warn "Port $port: already in use — verify not conflicting with Harbor"
  else
    pass "Port $port: available"
  fi
done

log ""
log "=== Assessment Summary ==="
log "FAIL: $FAIL_COUNT | WARN: $WARN_COUNT"
log "Report saved: $REPORT"

if [ "$FAIL_COUNT" -gt 0 ]; then
  log "$FAIL Infrastructure NOT ready — $FAIL_COUNT critical issue(s) must be resolved"
  exit 1
elif [ "$WARN_COUNT" -gt 0 ]; then
  log "$WARN Infrastructure conditionally ready — review $WARN_COUNT warning(s)"
  exit 0
else
  log "$PASS All checks passed — infrastructure ready for deployment"
  exit 0
fi
