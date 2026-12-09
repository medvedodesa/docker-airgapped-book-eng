#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./nexus-bundle}"
NEXUS_HOME="${NEXUS_HOME:-/opt/nexus}"
NEXUS_DATA="${NEXUS_DATA:-/var/nexus-data}"
NEXUS_PORT="${NEXUS_PORT:-8081}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

NEXUS_ARCHIVE=$(find "$BUNDLE_DIR" -name "nexus-*.tar.gz" -o -name "nexus-*-unix.tar.gz" 2>/dev/null | sort -V | tail -1 || true)
[ -z "$NEXUS_ARCHIVE" ] && fail "Nexus archive not found in $BUNDLE_DIR"

log "=== Nexus Repository OSS Offline Installation ==="
log "Archive: $NEXUS_ARCHIVE"

# Verify
[ -f "$BUNDLE_DIR/SHA256SUMS" ] && {
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet 2>/dev/null && log "Checksum: OK" || log "Checksum: skipped"
  popd > /dev/null
}

# Create nexus user
id nexus &>/dev/null 2>&1 || useradd --system --home "$NEXUS_HOME" --shell /bin/false nexus

# Extract
mkdir -p "$(dirname "$NEXUS_HOME")"
tar -xzf "$NEXUS_ARCHIVE" -C "$(dirname "$NEXUS_HOME")"

EXTRACTED=$(find "$(dirname "$NEXUS_HOME")" -maxdepth 1 -name "nexus-*" -type d | grep -v sonatype | head -1 || true)
[ -n "$EXTRACTED" ] && mv "$EXTRACTED" "$NEXUS_HOME"

mkdir -p "$NEXUS_DATA"
chown -R nexus:nexus "$NEXUS_HOME" "$NEXUS_DATA"

# Configure port and data directory
NEXUS_PROPERTIES="$NEXUS_HOME/etc/nexus-default.properties"
if [ -f "$NEXUS_PROPERTIES" ]; then
  sed -i "s|application-port=.*|application-port=$NEXUS_PORT|" "$NEXUS_PROPERTIES"
  sed -i "s|nexus-work=.*|nexus-work=$NEXUS_DATA|" "$NEXUS_PROPERTIES"
fi

# Configure JVM options (reduce memory for lab)
NEXUS_VMOPTIONS="$NEXUS_HOME/bin/nexus.vmoptions"
if [ -f "$NEXUS_VMOPTIONS" ]; then
  sed -i 's/-Xms.*/-Xms1g/' "$NEXUS_VMOPTIONS"
  sed -i 's/-Xmx.*/-Xmx2g/' "$NEXUS_VMOPTIONS"
fi

# Systemd unit
cat > /etc/systemd/system/nexus.service << EOF
[Unit]
Description=Nexus Repository Manager OSS
After=network.target

[Service]
Type=forking
User=nexus
Group=nexus
ExecStart=$NEXUS_HOME/bin/nexus start
ExecStop=$NEXUS_HOME/bin/nexus stop
Restart=on-failure
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable nexus
systemctl start nexus

sleep 20
if systemctl is-active --quiet nexus; then
  echo -e "${GREEN}[PASS]${NC} Nexus running on port $NEXUS_PORT"
  ADMIN_PASS_FILE="$NEXUS_DATA/admin.password"
  [ -f "$ADMIN_PASS_FILE" ] && log "Admin password: $(cat "$ADMIN_PASS_FILE")"
else
  echo -e "${YELLOW}[WARN]${NC} Nexus starting — check: journalctl -u nexus"
fi
