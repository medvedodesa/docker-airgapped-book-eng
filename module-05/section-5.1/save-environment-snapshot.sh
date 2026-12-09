#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; NC='\033[0m'

SNAPSHOT_DIR="${SNAPSHOT_DIR:-/var/lib/airgap/snapshots}"
SNAPSHOT_FILE="${SNAPSHOT_DIR}/snapshot-$(hostname)-$(date +%Y%m%d%H%M%S).txt"

mkdir -p "$SNAPSHOT_DIR"

{
  echo "=== Environment Snapshot ==="
  echo "Timestamp:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Hostname:   $(hostname -f 2>/dev/null || hostname)"
  echo ""

  echo "--- OS ---"
  cat /etc/os-release 2>/dev/null || uname -a
  echo ""

  echo "--- Kernel ---"
  uname -r
  echo ""

  echo "--- Docker Engine ---"
  if command -v docker &>/dev/null; then
    docker version 2>/dev/null || echo "Docker not running"
  else
    echo "Docker not installed"
  fi
  echo ""

  echo "--- containerd ---"
  if command -v containerd &>/dev/null; then
    containerd --version 2>/dev/null || echo "containerd version unavailable"
  else
    echo "containerd not found"
  fi
  echo ""

  echo "--- runc ---"
  if command -v runc &>/dev/null; then
    runc --version 2>/dev/null || true
  else
    echo "runc not found"
  fi
  echo ""

  echo "--- docker-compose / compose plugin ---"
  if docker compose version &>/dev/null 2>&1; then
    docker compose version
  elif command -v docker-compose &>/dev/null; then
    docker-compose --version
  else
    echo "docker-compose not found"
  fi
  echo ""

  echo "--- Storage Driver ---"
  if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
    docker info --format '{{.Driver}}' 2>/dev/null && \
    docker info --format 'Root Dir: {{.DockerRootDir}}' 2>/dev/null || true
  fi
  echo ""

  echo "--- /etc/docker/daemon.json ---"
  cat /etc/docker/daemon.json 2>/dev/null || echo "(not present)"
  echo ""

  echo "--- SELinux / AppArmor ---"
  if command -v getenforce &>/dev/null; then
    echo "SELinux: $(getenforce 2>/dev/null || echo 'unavailable')"
  fi
  if command -v aa-status &>/dev/null; then
    echo "AppArmor: $(aa-status --enabled 2>/dev/null && echo 'enabled' || echo 'disabled')"
  fi
  echo ""

  echo "--- FIPS Mode ---"
  if [ -f /proc/sys/crypto/fips_enabled ]; then
    echo "fips_enabled: $(cat /proc/sys/crypto/fips_enabled)"
  else
    echo "FIPS status not available"
  fi
  echo ""

  echo "--- Key sysctl ---"
  for p in net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables vm.overcommit_memory kernel.dmesg_restrict; do
    echo "$p = $(sysctl -n "$p" 2>/dev/null || echo 'unavailable')"
  done
  echo ""

  echo "--- Disk Layout ---"
  df -hT | grep -v "tmpfs\|devtmpfs\|overlay\|shm" || true
  echo ""

  echo "--- docker group members ---"
  getent group docker 2>/dev/null || echo "docker group not found"
  echo ""

  echo "--- Running Containers ---"
  if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
    docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null || echo "none"
  else
    echo "Docker not running"
  fi

} > "$SNAPSHOT_FILE"

echo -e "${GREEN}[PASS]${NC} Environment snapshot saved: $SNAPSHOT_FILE"
echo "       This file is the CM-6 configuration baseline artifact for C-1.4-3."
echo "       Retain until next authorized change and include in ATO documentation."
sha256sum "$SNAPSHOT_FILE"
