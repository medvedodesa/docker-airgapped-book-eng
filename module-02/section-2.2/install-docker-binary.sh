#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./docker-bundle}"
INSTALL_PREFIX="${INSTALL_PREFIX:-/usr/local}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

BINARY_ARCHIVE=$(find "$BUNDLE_DIR" -name "docker-*.tgz" -o -name "docker-*.tar.gz" 2>/dev/null | head -1 || true)
[ -z "$BINARY_ARCHIVE" ] && fail "No Docker binary archive (docker-*.tgz) found in $BUNDLE_DIR"

log "=== Docker Binary Installation (no package manager) ==="
log "Archive: $BINARY_ARCHIVE"

# Verify integrity
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  EXPECTED=$(grep "$(basename "$BINARY_ARCHIVE")" "$BUNDLE_DIR/SHA256SUMS" | awk '{print $1}' || true)
  if [ -n "$EXPECTED" ]; then
    ACTUAL=$(sha256sum "$BINARY_ARCHIVE" | awk '{print $1}')
    [ "$ACTUAL" = "$EXPECTED" ] && log "Checksum: OK" || fail "Checksum mismatch for archive"
  fi
fi

# Extract and install binaries
EXTRACT_DIR=$(mktemp -d)
trap 'rm -rf "$EXTRACT_DIR"' EXIT

log "Extracting binaries..."
tar -xzf "$BINARY_ARCHIVE" -C "$EXTRACT_DIR"
DOCKER_DIR=$(find "$EXTRACT_DIR" -maxdepth 2 -name "dockerd" -type f | xargs dirname 2>/dev/null | head -1)
[ -z "$DOCKER_DIR" ] && fail "dockerd not found in archive"

log "Installing binaries to $INSTALL_PREFIX/bin..."
install -m 0755 "$DOCKER_DIR"/* "$INSTALL_PREFIX/bin/"

# Create required directories
for dir in /etc/docker /var/lib/docker /var/run/docker; do
  mkdir -p "$dir"
done

# containerd requires its own state directory
mkdir -p /var/lib/containerd /run/containerd

# Generate systemd unit for containerd
cat > /etc/systemd/system/containerd.service << 'EOF'
[Unit]
Description=containerd container runtime
After=network.target

[Service]
ExecStartPre=-/sbin/modprobe overlay
ExecStart=/usr/local/bin/containerd
Restart=always
RestartSec=5
Delegate=yes
KillMode=process
OOMScoreAdjust=-999
LimitNOFILE=1048576
LimitNPROC=infinity
LimitCORE=infinity

[Install]
WantedBy=multi-user.target
EOF

# Generate systemd unit for dockerd
cat > /etc/systemd/system/docker.service << 'EOF'
[Unit]
Description=Docker Application Container Engine
After=network-online.target containerd.service
Wants=network-online.target
Requires=containerd.service

[Service]
Type=notify
ExecStart=/usr/local/bin/dockerd -H fd:// --containerd=/run/containerd/containerd.sock
ExecReload=/bin/kill -s HUP $MAINPID
Restart=always
RestartSec=5
StartLimitInterval=0
StartLimitBurst=3
LimitNOFILE=infinity
LimitNPROC=infinity
LimitCORE=infinity

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/docker.socket << 'EOF'
[Unit]
Description=Docker Socket for the API

[Socket]
ListenStream=/var/run/docker.sock
SocketMode=0660
SocketUser=root
SocketGroup=docker

[Install]
WantedBy=sockets.target
EOF

# Create docker group
getent group docker &>/dev/null || groupadd docker

log "Reloading systemd and starting services..."
systemctl daemon-reload
systemctl enable containerd docker
systemctl start containerd
sleep 2
systemctl start docker

RETRIES=10
while ! docker info &>/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
  sleep 2; ((RETRIES--))
done
[ "$RETRIES" -eq 0 ] && fail "Docker daemon failed to start after binary installation"

echo -e "${GREEN}[PASS]${NC} Docker binary installation complete"
echo -e "${GREEN}[PASS]${NC} $(docker version --format 'docker-ce: {{.Server.Version}}')"
log "Run verify-installation.sh to complete verification"
