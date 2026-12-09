#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"; INFO="${BLUE}[INFO]${NC}"

VLAN_INDICATORS=0
AIRGAP_INDICATORS=0

log() { echo -e "$1"; }

log "=== VLAN vs Physical Air Gap Analysis ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Check 1: VLAN-tagged interfaces (802.1Q)
log "--- Check 1: 802.1Q VLAN Interfaces ---"
VLAN_IFACES=$(ip link show | grep -i "802.1Q\|vlan\|@" | grep -v "lo:" || true)
if [ -n "$VLAN_IFACES" ]; then
  log "$WARN VLAN-tagged interfaces detected — suggests software-defined isolation:"
  echo "$VLAN_IFACES"
  ((VLAN_INDICATORS++))
else
  log "$PASS No 802.1Q VLAN interfaces found"
  ((AIRGAP_INDICATORS++))
fi

# Check 2: Count physical vs virtual interfaces
log ""
log "--- Check 2: Physical Network Interface Count ---"
PHYS_IFACES=()
while IFS= read -r iface; do
  # Interfaces in /sys/class/net with a device/driver link are physical
  if [ -e "/sys/class/net/$iface/device" ]; then
    PHYS_IFACES+=("$iface")
  fi
done < <(ls /sys/class/net/ | grep -v lo)

log "$INFO Physical interfaces: ${#PHYS_IFACES[@]} — ${PHYS_IFACES[*]:-none}"
if [ "${#PHYS_IFACES[@]}" -ge 1 ]; then
  log "$PASS Physical NIC(s) present — hardware-based isolation possible"
  ((AIRGAP_INDICATORS++))
else
  log "$WARN No physical NICs detected — may be a VM with virtual-only networking"
  ((VLAN_INDICATORS++))
fi

# Check 3: Bridge interfaces (Docker/KVM bridges suggest software network stacking)
log ""
log "--- Check 3: Bridge Interfaces ---"
BRIDGES=$(ip link show type bridge 2>/dev/null | grep -v "docker\|virbr" | awk -F': ' '{print $2}' || true)
if [ -n "$BRIDGES" ]; then
  log "$WARN Non-Docker bridge interfaces found — review for VLAN bridging:"
  echo "$BRIDGES"
  ((VLAN_INDICATORS++))
else
  log "$PASS No unexpected bridge interfaces"
fi

# Check 4: Check for bonding (physical layer redundancy — typical in real air-gap)
log ""
log "--- Check 4: Network Bonding (Physical Redundancy Indicator) ---"
if ls /sys/class/net/bond* &>/dev/null 2>&1 || ls /proc/net/bonding/ &>/dev/null 2>&1; then
  log "$INFO Bonded interface found — physical NIC bonding indicates hardware-level network"
  ((AIRGAP_INDICATORS++))
else
  log "$INFO No bonding detected"
fi

# Check 5: Check for routing between multiple network segments
log ""
log "--- Check 5: Multi-Segment Routing ---"
ROUTE_COUNT=$(ip route show | grep -v "^default\|^169\.254\|proto kernel" | wc -l)
if [ "$ROUTE_COUNT" -gt 3 ]; then
  log "$WARN Multiple network routes ($ROUTE_COUNT) — possible multi-VLAN routing:"
  ip route show | grep -v "proto kernel" | tee
  ((VLAN_INDICATORS++))
else
  log "$PASS Simple routing table ($ROUTE_COUNT entries) — consistent with isolated segment"
  ((AIRGAP_INDICATORS++))
fi

# Check 6: Managed switch indicator via LLDP
log ""
log "--- Check 6: LLDP / Managed Switch Detection ---"
if command -v lldpctl &>/dev/null; then
  LLDP_OUT=$(lldpctl 2>/dev/null || true)
  if echo "$LLDP_OUT" | grep -qi "vlan\|802.1q"; then
    log "$WARN LLDP reports VLAN capability on connected switch port"
    ((VLAN_INDICATORS++))
  else
    log "$INFO LLDP available but no VLAN capability reported"
  fi
else
  log "$INFO lldpctl not available — cannot probe switch VLAN capability"
fi

# Check 7: Presence of virtualization layer
log ""
log "--- Check 7: Virtualization Layer Detection ---"
if systemd-detect-virt --quiet 2>/dev/null; then
  VIRT=$(systemd-detect-virt 2>/dev/null || echo "unknown")
  log "$WARN Running inside virtualization: $VIRT"
  log "       Physical air gap requires bare-metal deployment per NIST SP 800-53 SC-7"
  ((VLAN_INDICATORS++))
else
  log "$PASS Running on bare metal — physical air gap implementation is possible"
  ((AIRGAP_INDICATORS++))
fi

log ""
log "=== Analysis Summary ==="
log "$INFO Air gap indicators:   $AIRGAP_INDICATORS"
log "$INFO VLAN isolation indicators: $VLAN_INDICATORS"
log ""

if [ "$VLAN_INDICATORS" -gt "$AIRGAP_INDICATORS" ]; then
  log "${RED}[FINDING]${NC} Evidence suggests VLAN-based isolation rather than physical air gap."
  log "         FISMA High / DoD classified systems require physical separation (SC-7)."
  log "         VLAN ACLs do NOT satisfy the physical isolation requirement."
  exit 1
elif [ "$VLAN_INDICATORS" -gt 0 ]; then
  log "${YELLOW}[MIXED]${NC} Both physical and VLAN indicators present — manual review required."
  log "         Document physical topology and verify with network diagram signed by ISSO."
  exit 0
else
  log "$PASS Configuration consistent with physical air gap isolation."
  exit 0
fi
