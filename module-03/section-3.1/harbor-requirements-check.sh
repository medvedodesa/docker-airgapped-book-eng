#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FAIL_COUNT=0; WARN_COUNT=0
log() { echo -e "$1"; }
pass() { log "$PASS $1"; }
fail() { log "$FAIL $1"; ((FAIL_COUNT++)); }
warn() { log "$WARN $1"; ((WARN_COUNT++)); }

log "=== Harbor Requirements Check ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# RAM
log "--- Memory ---"
RAM_GB=$(( $(grep MemTotal /proc/meminfo | awk '{print $2}') / 1024 / 1024 ))
if [ "$RAM_GB" -ge 16 ]; then
  pass "RAM: ${RAM_GB}GB (≥16GB)"
elif [ "$RAM_GB" -ge 8 ]; then
  warn "RAM: ${RAM_GB}GB (minimum 8GB met, 16GB recommended)"
else
  fail "RAM: ${RAM_GB}GB — below Harbor minimum 8GB"
fi

# Disk space /data
log ""
log "--- Storage ---"
DATA_AVAIL=$(df -BG "${HARBOR_DATA_DIR:-/data}" 2>/dev/null | awk 'NR==2 {gsub("G",""); print $4}' || \
             df -BG / | awk 'NR==2 {gsub("G",""); print $4}')
if [ "${DATA_AVAIL:-0}" -ge 100 ]; then
  pass "Harbor data dir: ${DATA_AVAIL}GB free"
elif [ "${DATA_AVAIL:-0}" -ge 40 ]; then
  warn "Harbor data dir: ${DATA_AVAIL}GB free (40GB minimum, 100GB+ recommended)"
else
  fail "Harbor data dir: ${DATA_AVAIL}GB free — minimum 40GB required"
fi

# Docker
log ""
log "--- Docker ---"
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  DOCKER_VER=$(docker version --format '{{.Server.Version}}')
  DOCKER_MAJOR=$(echo "$DOCKER_VER" | cut -d. -f1)
  if [ "$DOCKER_MAJOR" -ge 20 ]; then
    pass "Docker: $DOCKER_VER (≥20.10 required)"
  else
    fail "Docker: $DOCKER_VER — Harbor requires ≥20.10"
  fi
else
  fail "Docker not installed or daemon not running"
fi

# docker-compose
log ""
log "--- Docker Compose ---"
if docker compose version &>/dev/null 2>&1; then
  pass "docker compose plugin: $(docker compose version)"
elif command -v docker-compose &>/dev/null; then
  pass "docker-compose: $(docker-compose --version)"
else
  fail "docker-compose not found — required for Harbor installation"
fi

# Ports
log ""
log "--- Required Ports ---"
for port in 80 443 4443; do
  if ss -tlnp 2>/dev/null | grep -q ":$port "; then
    warn "Port $port: in use — may conflict with Harbor"
  else
    pass "Port $port: available"
  fi
done

# Hostname / DNS
log ""
log "--- Hostname and DNS ---"
HARBOR_HOSTNAME="${HARBOR_HOSTNAME:-harbor.internal}"
if hostname -f 2>/dev/null | grep -q "\."; then
  pass "FQDN: $(hostname -f)"
else
  warn "FQDN not configured — Harbor TLS cert generation requires a proper hostname"
fi
if getent hosts "$HARBOR_HOSTNAME" &>/dev/null 2>&1; then
  pass "DNS: $HARBOR_HOSTNAME resolves"
else
  warn "DNS: $HARBOR_HOSTNAME does not resolve — add to /etc/hosts or DNS"
fi

log ""
log "=== Summary ==="
log "FAIL: $FAIL_COUNT | WARN: $WARN_COUNT"
[ "$FAIL_COUNT" -gt 0 ] && exit 1 || exit 0
