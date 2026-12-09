#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./coredns-bundle}"
INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"
COREDNS_CONFIG="${COREDNS_CONFIG:-/etc/coredns}"
INTERNAL_DOMAIN="${INTERNAL_DOMAIN:-internal}"
LISTEN_ADDR="${LISTEN_ADDR:-127.0.0.1:53}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

COREDNS_BIN=$(find "$BUNDLE_DIR" -name "coredns" -type f 2>/dev/null | head -1 || true)
[ -z "$COREDNS_BIN" ] && fail "coredns binary not found in $BUNDLE_DIR"

log "=== CoreDNS Installation (Air-Gapped) ==="
log "Binary: $COREDNS_BIN"

# Verify checksum
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  EXPECTED=$(grep "coredns$\b\|/coredns " "$BUNDLE_DIR/SHA256SUMS" | awk '{print $1}' | head -1 || true)
  if [ -n "$EXPECTED" ]; then
    ACTUAL=$(sha256sum "$COREDNS_BIN" | awk '{print $1}')
    [ "$ACTUAL" = "$EXPECTED" ] && log "Checksum: OK" || fail "Checksum mismatch"
  fi
fi

install -m 0755 "$COREDNS_BIN" "$INSTALL_DIR/coredns"
mkdir -p "$COREDNS_CONFIG"

# Generate Corefile
cat > "$COREDNS_CONFIG/Corefile" << EOF
# CoreDNS configuration for air-gapped enclave
# Authoritative for .internal zone, forward everything else to enclave DNS

$INTERNAL_DOMAIN:53 {
    file $COREDNS_CONFIG/zones/$INTERNAL_DOMAIN.zone
    log
    errors
    health :8080
}

.:53 {
    # Forward to internal upstream DNS (replace with your resolver)
    forward . ${UPSTREAM_DNS:-127.0.0.53}
    cache 30
    errors
    log
    health :8080
}
EOF

mkdir -p "$COREDNS_CONFIG/zones"

# Generate example zone file
cat > "$COREDNS_CONFIG/zones/$INTERNAL_DOMAIN.zone" << EOF
\$ORIGIN $INTERNAL_DOMAIN.
\$TTL 300

@   IN  SOA ns1.$INTERNAL_DOMAIN. admin.$INTERNAL_DOMAIN. (
        $(date +%Y%m%d01)  ; serial
        3600       ; refresh
        900        ; retry
        86400      ; expire
        300 )      ; minimum TTL

    IN  NS  ns1.$INTERNAL_DOMAIN.

ns1     IN  A   ${DNS_HOST_IP:-10.0.0.1}
harbor  IN  A   ${HARBOR_IP:-10.0.0.10}
vault   IN  A   ${VAULT_IP:-10.0.0.11}
gitlab  IN  A   ${GITLAB_IP:-10.0.0.12}
EOF

log "Corefile: $COREDNS_CONFIG/Corefile"
log "Zone file: $COREDNS_CONFIG/zones/$INTERNAL_DOMAIN.zone"

# Create systemd unit
cat > /etc/systemd/system/coredns.service << EOF
[Unit]
Description=CoreDNS — Internal DNS for air-gapped enclave
After=network-online.target

[Service]
Type=simple
User=coredns
ExecStart=$INSTALL_DIR/coredns -conf $COREDNS_CONFIG/Corefile
Restart=on-failure
RestartSec=5
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF

# Create coredns user
id coredns &>/dev/null 2>&1 || useradd --system --no-create-home --shell /sbin/nologin coredns
chown -R coredns:coredns "$COREDNS_CONFIG"

systemctl daemon-reload
systemctl enable coredns
systemctl start coredns

sleep 2
if systemctl is-active --quiet coredns; then
  echo -e "${GREEN}[PASS]${NC} CoreDNS running"
  echo ""
  echo -e "${YELLOW}[ACTION]${NC} Update daemon.json:"
  echo '  {"dns": ["127.0.0.1"], "dns-search": ["internal"]}'
  echo "         Then update /etc/resolv.conf: nameserver 127.0.0.1"
else
  echo -e "${RED}[FAIL]${NC} CoreDNS failed to start — check: journalctl -u coredns"
fi
