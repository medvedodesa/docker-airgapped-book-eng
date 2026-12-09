#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT="readiness-$(hostname)-$(date +%Y%m%d).txt"
FAIL_COUNT=0; WARN_COUNT=0

log() { echo -e "$1" | tee -a "$REPORT"; }
pass() { log "$PASS $1"; }
fail() { log "$FAIL $1"; ((FAIL_COUNT++)); }
warn() { log "$WARN $1"; ((WARN_COUNT++)); }

log "=== System Readiness Check for Docker Installation ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "OS: $(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"' || uname -s)"
log ""

# Kernel version
log "--- Kernel Version ---"
KERNEL=$(uname -r)
KERNEL_MAJOR=$(uname -r | cut -d. -f1)
KERNEL_MINOR=$(uname -r | cut -d. -f2)
log "Kernel: $KERNEL"
if [ "$KERNEL_MAJOR" -ge 5 ] && [ "$KERNEL_MINOR" -ge 4 ]; then
  pass "Kernel ≥5.4 (recommended)"
elif [ "$KERNEL_MAJOR" -ge 4 ]; then
  warn "Kernel $KERNEL: ≥4.0 minimum met, but ≥5.4 strongly recommended for overlay2 + eBPF"
else
  fail "Kernel $KERNEL: below minimum 4.0 — Docker requires kernel ≥4.0"
fi

# Filesystem type for /var/lib/docker
log ""
log "--- Filesystem Type ---"
if mountpoint -q /var/lib/docker 2>/dev/null; then
  FS_TYPE=$(df -T /var/lib/docker | awk 'NR==2 {print $2}')
  MOUNT_SOURCE=$(df /var/lib/docker | awk 'NR==2 {print $1}')
  log "Filesystem: $FS_TYPE on $MOUNT_SOURCE"
  if [ "$FS_TYPE" = "xfs" ]; then
    FTYPE=$(xfs_info /var/lib/docker 2>/dev/null | grep -o "ftype=[0-9]" | cut -d= -f2 || echo "0")
    if [ "$FTYPE" = "1" ]; then
      pass "XFS with ftype=1 — overlay2 supported"
    else
      fail "XFS with ftype=0 — overlay2 requires ftype=1. Reformat with: mkfs.xfs -n ftype=1"
    fi
  elif [ "$FS_TYPE" = "ext4" ]; then
    pass "ext4 — overlay2 supported"
  elif [ "$FS_TYPE" = "btrfs" ]; then
    warn "btrfs — supported but not recommended for production RHEL/Ubuntu with Docker"
  else
    fail "Filesystem $FS_TYPE not supported by overlay2 storage driver"
  fi
else
  warn "/var/lib/docker not on a separate partition — recommend dedicated partition for production (C-1.4-3)"
  FS_TYPE=$(df -T /var | awk 'NR==2 {print $2}')
  log "  /var filesystem: $FS_TYPE"
  if [ "$FS_TYPE" = "xfs" ]; then
    FTYPE=$(xfs_info /var 2>/dev/null | grep -o "ftype=[0-9]" | cut -d= -f2 || echo "0")
    [ "$FTYPE" != "1" ] && fail "XFS /var has ftype=0 — overlay2 will fail"
  fi
fi

# Required kernel modules
log ""
log "--- Kernel Modules ---"
REQUIRED_MODULES=("overlay" "br_netfilter" "ip_tables" "iptable_filter" "iptable_nat")
for mod in "${REQUIRED_MODULES[@]}"; do
  if lsmod | grep -q "^${mod}\b" 2>/dev/null || modprobe -n "$mod" &>/dev/null 2>&1; then
    pass "Module: $mod"
  else
    fail "Module $mod: not loaded and cannot be loaded — required for Docker networking"
  fi
done

# sysctl parameters
log ""
log "--- sysctl Parameters ---"
declare -A SYSCTL_REQUIRED=(
  ["net.ipv4.ip_forward"]="1"
  ["net.bridge.bridge-nf-call-iptables"]="1"
  ["net.bridge.bridge-nf-call-ip6tables"]="1"
  ["vm.overcommit_memory"]="1"
)
for param in "${!SYSCTL_REQUIRED[@]}"; do
  expected="${SYSCTL_REQUIRED[$param]}"
  actual=$(sysctl -n "$param" 2>/dev/null || echo "unavailable")
  if [ "$actual" = "$expected" ]; then
    pass "sysctl $param=$actual"
  elif [ "$actual" = "unavailable" ]; then
    warn "sysctl $param: unavailable (module may not be loaded)"
  else
    fail "sysctl $param=$actual (expected $expected)"
  fi
done

# Disk space
log ""
log "--- Disk Space ---"
ROOT_AVAIL=$(df -BG / | awk 'NR==2 {gsub("G",""); print $4}')
if [ "$ROOT_AVAIL" -ge 20 ]; then
  pass "Root partition: ${ROOT_AVAIL}GB free"
else
  fail "Root partition: ${ROOT_AVAIL}GB free — 20GB minimum required"
fi

# FIPS mode
log ""
log "--- FIPS 140 Mode ---"
FIPS_STATUS="unknown"
if [ -f /proc/sys/crypto/fips_enabled ]; then
  FIPS_ENABLED=$(cat /proc/sys/crypto/fips_enabled)
  FIPS_STATUS=$( [ "$FIPS_ENABLED" = "1" ] && echo "enabled" || echo "disabled" )
elif command -v fips-mode-setup &>/dev/null; then
  FIPS_STATUS=$(fips-mode-setup --check 2>/dev/null | grep -o "enabled\|disabled" | head -1 || echo "unknown")
fi
log "FIPS status: $FIPS_STATUS"
if [ "$FIPS_STATUS" = "enabled" ]; then
  warn "FIPS mode enabled — verify Docker and containerd are FIPS-compatible builds"
  warn "       RHEL FIPS-validated Docker packages required for FISMA High environments"
else
  log "      FIPS disabled — acceptable for non-classified enclaves"
fi

# SELinux
log ""
log "--- SELinux Status ---"
if command -v getenforce &>/dev/null; then
  SELINUX=$(getenforce 2>/dev/null || echo "unknown")
  if [ "$SELINUX" = "Enforcing" ]; then
    pass "SELinux: Enforcing"
  elif [ "$SELINUX" = "Permissive" ]; then
    warn "SELinux: Permissive — set to Enforcing before production deployment"
  else
    fail "SELinux: $SELINUX — required to be Enforcing on RHEL systems"
  fi
else
  log "      SELinux not available (non-RHEL system)"
fi

log ""
log "=== Summary ==="
log "FAIL: $FAIL_COUNT | WARN: $WARN_COUNT"
log "Report saved: $REPORT"

if [ "$FAIL_COUNT" -gt 0 ]; then
  log "$FAIL C-1.4-1: FAIL — host not ready for Docker installation ($FAIL_COUNT issue(s))"
  exit 1
else
  log "$PASS C-1.4-1: PASS — host ready for Docker installation"
  exit 0
fi
