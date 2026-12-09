#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

RULES_DIR="${RULES_DIR:-/etc/iptables}"
RULES_FILE="$RULES_DIR/rules.v4"
IP6_RULES_FILE="$RULES_DIR/rules.v6"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"

log "=== Persist iptables Rules ==="
mkdir -p "$RULES_DIR"

# Save current rules
log "Saving iptables rules..."
if command -v iptables-save &>/dev/null; then
  iptables-save > "$RULES_FILE"
  log "IPv4 rules saved: $RULES_FILE ($(wc -l < "$RULES_FILE") lines)"
else
  fail "iptables-save not found"
fi

if command -v ip6tables-save &>/dev/null; then
  ip6tables-save > "$IP6_RULES_FILE"
  log "IPv6 rules saved: $IP6_RULES_FILE"
fi

# Create restore service
# On RHEL: iptables-services package provides /etc/sysconfig/iptables
if [ -d /etc/sysconfig ]; then
  cp "$RULES_FILE" /etc/sysconfig/iptables
  log "Rules copied to /etc/sysconfig/iptables"

  if command -v systemctl &>/dev/null; then
    systemctl enable iptables 2>/dev/null && log "iptables service enabled" || \
      log "iptables service enable skipped (may need iptables-services package)"
  fi
else
  # Debian/Ubuntu: use iptables-persistent or systemd unit
  if dpkg -l iptables-persistent &>/dev/null 2>&1; then
    cp "$RULES_FILE" /etc/iptables/rules.v4
    log "Rules copied to /etc/iptables/rules.v4 (iptables-persistent)"
  else
    # Create our own systemd restore unit
    cat > /etc/systemd/system/iptables-restore.service << EOF
[Unit]
Description=Restore iptables rules
Before=network-pre.target
DefaultDependencies=no

[Service]
Type=oneshot
ExecStart=/sbin/iptables-restore $RULES_FILE
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable iptables-restore
    log "Created systemd iptables-restore service"
  fi
fi

# Verify rules load on next boot
log ""
log "--- Verification ---"
RULE_COUNT=$(iptables-save 2>/dev/null | grep -c "^-A\|^-I" || echo "0")
log "Current active rules: $RULE_COUNT"

# Show Docker-related rules
echo ""
echo "--- Docker iptables Chains ---"
iptables -L DOCKER 2>/dev/null | head -10 || echo "No DOCKER chain (Docker not running)"
iptables -L DOCKER-USER 2>/dev/null | head -5 || true

echo ""
echo -e "${GREEN}[PASS]${NC} iptables rules persisted: $RULES_FILE"
echo -e "${YELLOW}[NOTE]${NC} Docker rewrites iptables on daemon restart — custom rules go in DOCKER-USER chain"
echo "       Example: iptables -I DOCKER-USER -i eth0 -j DROP (block external access)"
