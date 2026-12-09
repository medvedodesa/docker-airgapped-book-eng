#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./docker-bundle}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

log "=== Docker Installation (RHEL/CentOS) ==="
log "Bundle: $BUNDLE_DIR"

# Verify bundle integrity first
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  log "Verifying bundle checksums..."
  pushd "$BUNDLE_DIR" > /dev/null
  if sha256sum --check SHA256SUMS --quiet 2>/dev/null; then
    log "Bundle integrity: OK"
  else
    fail "Bundle integrity check FAILED — do not install from corrupted bundle"
  fi
  popd > /dev/null
fi

# container-selinux is a hard requirement on RHEL for correct SELinux integration
log "Checking container-selinux..."
if ! rpm -q container-selinux &>/dev/null 2>&1; then
  SELINUX_RPM=$(find "$BUNDLE_DIR" -name "container-selinux*.rpm" 2>/dev/null | sort -V | tail -1 || true)
  if [ -n "$SELINUX_RPM" ]; then
    log "Installing container-selinux from bundle..."
    rpm -ivh "$SELINUX_RPM" 2>&1 | tail -3
  else
    warn "container-selinux not found in bundle — Docker may fail with SELinux errors"
    warn "       Add container-selinux to your bundle download list"
  fi
else
  log "container-selinux already installed: $(rpm -q container-selinux)"
fi

# Install in correct order
declare -a INSTALL_ORDER=("containerd.io" "docker-ce-cli" "docker-ce" "docker-buildx-plugin" "docker-compose-plugin")

for pkg_prefix in "${INSTALL_ORDER[@]}"; do
  PKG_FILE=$(find "$BUNDLE_DIR" -name "${pkg_prefix}*.rpm" ! -name "*.src.rpm" 2>/dev/null | sort -V | tail -1 || true)
  if [ -z "$PKG_FILE" ]; then
    warn "Package not found: ${pkg_prefix}*.rpm — skipping"
    continue
  fi

  log "Installing: $(basename "$PKG_FILE")"
  if rpm -ivh --nodeps "$PKG_FILE" 2>&1 | tail -3; then
    echo -e "${GREEN}[PASS]${NC} Installed: $(basename "$PKG_FILE")"
  else
    # Try upgrade if already installed
    rpm -Uvh --nodeps "$PKG_FILE" 2>&1 | tail -3 || warn "Could not install $(basename "$PKG_FILE")"
  fi
done

# Post-STIG fix: ip_forward may be disabled by STIG network hardening
log "Checking net.ipv4.ip_forward..."
if [ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null)" != "1" ]; then
  warn "net.ipv4.ip_forward=0 — setting to 1 (required by Docker, disabled by STIG)"
  cat > /etc/sysctl.d/99-docker.conf << 'EOF'
# Required for Docker container networking
# DISA STIG RHEL-08-040280 disables this; Docker requires it re-enabled
net.ipv4.ip_forward = 1
EOF
  sysctl -p /etc/sysctl.d/99-docker.conf
fi

systemctl daemon-reload
systemctl enable docker
systemctl start docker

RETRIES=10
while ! docker info &>/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
  sleep 2; ((RETRIES--))
done
[ "$RETRIES" -eq 0 ] && fail "Docker daemon failed to start"

DOCKER_VER=$(docker version --format '{{.Server.Version}}')
CONTAINERD_VER=$(containerd --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
echo -e "${GREEN}[PASS]${NC} docker-ce: $DOCKER_VER"
echo -e "${GREEN}[PASS]${NC} containerd.io: $CONTAINERD_VER"
echo -e "${GREEN}[PASS]${NC} SELinux: $(getenforce 2>/dev/null || echo 'unavailable')"

log "Run verify-installation.sh to complete post-install verification (C-2.2-3)"
