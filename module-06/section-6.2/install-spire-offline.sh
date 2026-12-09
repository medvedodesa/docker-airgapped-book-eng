#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./spire-bundle}"
INSTALL_DIR="${INSTALL_DIR:-/opt/spire}"
SPIRE_VERSION="${SPIRE_VERSION:-1.9.6}"
DATA_DIR="${DATA_DIR:-/var/lib/spire}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

# Find binaries
SPIRE_SERVER_BIN=$(find "$BUNDLE_DIR" -name "spire-server" -type f 2>/dev/null | head -1 || true)
SPIRE_AGENT_BIN=$(find "$BUNDLE_DIR" -name "spire-agent" -type f 2>/dev/null | head -1 || true)

[ -z "$SPIRE_SERVER_BIN" ] && fail "spire-server binary not found in $BUNDLE_DIR"
[ -z "$SPIRE_AGENT_BIN" ] && fail "spire-agent binary not found in $BUNDLE_DIR"

log "=== SPIRE Offline Installation ==="
log "Bundle: $BUNDLE_DIR"
log "Install: $INSTALL_DIR"

# Verify checksums
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  log "Verifying bundle integrity..."
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet || fail "Bundle integrity check FAILED"
  popd > /dev/null
fi

# Install binaries
mkdir -p "$INSTALL_DIR/bin" "$INSTALL_DIR/conf" "$DATA_DIR/server" "$DATA_DIR/agent"
install -m 0755 "$SPIRE_SERVER_BIN" "$INSTALL_DIR/bin/spire-server"
install -m 0755 "$SPIRE_AGENT_BIN" "$INSTALL_DIR/bin/spire-agent"

# Create symlinks
ln -sf "$INSTALL_DIR/bin/spire-server" /usr/local/bin/spire-server 2>/dev/null || true
ln -sf "$INSTALL_DIR/bin/spire-agent" /usr/local/bin/spire-agent 2>/dev/null || true

log "Binaries installed: spire-server $(spire-server --version 2>/dev/null | head -1 || echo 'unknown')"

# Create default server config
cat > "$INSTALL_DIR/conf/server.conf" << EOF
server {
    bind_address = "0.0.0.0"
    bind_port = "8081"
    socket_path = "/tmp/spire-server/private/api.sock"
    trust_domain = "airgap.local"
    data_dir = "$DATA_DIR/server"
    log_level = "INFO"
    ca_ttl = "168h"
    default_svid_ttl = "1h"
    ca_key_type = "ec-p256"
    ca_subject {
        country = ["US"]
        organization = ["AirGap Enclave"]
        common_name = ""
    }
}

plugins {
    DataStore "sql" {
        plugin_data {
            database_type = "sqlite3"
            connection_string = "$DATA_DIR/server/datastore.sqlite3"
        }
    }
    KeyManager "disk" {
        plugin_data {
            keys_path = "$DATA_DIR/server/keys.json"
        }
    }
    NodeAttestor "join_token" {
        plugin_data {}
    }
}
EOF

# Create default agent config
cat > "$INSTALL_DIR/conf/agent.conf" << EOF
agent {
    data_dir = "$DATA_DIR/agent"
    log_level = "INFO"
    server_address = "spire-server.internal"
    server_port = "8081"
    socket_path = "/tmp/spire-agent/public/api.sock"
    trust_bundle_path = "$DATA_DIR/agent/bootstrap.crt"
    trust_domain = "airgap.local"
}

plugins {
    NodeAttestor "join_token" {
        plugin_data {}
    }
    KeyManager "memory" {
        plugin_data {}
    }
    WorkloadAttestor "unix" {
        plugin_data {
            discover_workload_path = true
        }
    }
    WorkloadAttestor "docker" {
        plugin_data {}
    }
}
EOF

# Systemd units
mkdir -p /tmp/spire-server/private /tmp/spire-agent/public

cat > /etc/systemd/system/spire-server.service << EOF
[Unit]
Description=SPIRE Server
After=network-online.target

[Service]
Type=simple
ExecStart=$INSTALL_DIR/bin/spire-server run -config $INSTALL_DIR/conf/server.conf
Restart=on-failure
RestartSec=5
RuntimeDirectory=spire-server

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/spire-agent.service << EOF
[Unit]
Description=SPIRE Agent
After=spire-server.service

[Service]
Type=simple
ExecStart=$INSTALL_DIR/bin/spire-agent run -config $INSTALL_DIR/conf/agent.conf
Restart=on-failure
RestartSec=5
RuntimeDirectory=spire-agent

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable spire-server spire-agent

log "Starting SPIRE Server..."
systemctl start spire-server

RETRIES=10
while ! spire-server healthcheck -socketPath /tmp/spire-server/private/api.sock &>/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
  sleep 3; ((RETRIES--))
done

if [ "$RETRIES" -gt 0 ]; then
  echo -e "${GREEN}[PASS]${NC} SPIRE Server running"
  log "Generate join token for agent: spire-server token generate -spiffeID spiffe://airgap.local/agent/host1"
else
  warn "SPIRE Server health check timed out — check: journalctl -u spire-server"
fi

echo -e "${GREEN}[PASS]${NC} SPIRE installation complete: $INSTALL_DIR"
