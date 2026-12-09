#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./docker-bundle}"
VERSIONS_MANIFEST="${BUNDLE_DIR}/versions-manifest.txt"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

log "=== Docker Installation (Debian/Ubuntu) ==="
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

# Install in correct dependency order
declare -a INSTALL_ORDER=("containerd.io" "docker-ce-cli" "docker-ce" "docker-buildx-plugin" "docker-compose-plugin")

for pkg_prefix in "${INSTALL_ORDER[@]}"; do
  PKG_FILE=$(find "$BUNDLE_DIR" -name "${pkg_prefix}*.deb" 2>/dev/null | sort -V | tail -1 || true)
  if [ -z "$PKG_FILE" ]; then
    warn "Package not found in bundle: ${pkg_prefix}*.deb — skipping"
    continue
  fi

  log "Installing: $(basename "$PKG_FILE")"
  if dpkg -i "$PKG_FILE" 2>&1; then
    echo -e "${GREEN}[PASS]${NC} Installed: $(basename "$PKG_FILE")"
  else
    # Try fixing broken dependencies from bundle
    warn "dpkg error — attempting dependency fix from bundle..."
    find "$BUNDLE_DIR" -name "*.deb" | xargs dpkg -i 2>/dev/null || true
    dpkg --configure -a 2>/dev/null || true
  fi
done

# Enable and start Docker
log "Enabling and starting Docker service..."
systemctl daemon-reload
systemctl enable docker
systemctl start docker

# Wait for Docker to be ready
RETRIES=10
while ! docker info &>/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
  sleep 2; ((RETRIES--))
done
[ "$RETRIES" -eq 0 ] && fail "Docker daemon did not start within timeout"

# Post-install verification
log "Running post-install verification..."
DOCKER_VER=$(docker version --format '{{.Server.Version}}')
CONTAINERD_VER=$(containerd --version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)

echo -e "${GREEN}[PASS]${NC} docker-ce: $DOCKER_VER"
echo -e "${GREEN}[PASS]${NC} containerd.io: $CONTAINERD_VER"

# Test container
log "Running test container..."
if docker run --rm --pull never alpine:latest echo "Docker installation verified" 2>/dev/null || \
   docker run --rm alpine echo "Docker installation verified" 2>/dev/null; then
  echo -e "${GREEN}[PASS]${NC} Test container ran successfully"
else
  warn "Test container failed — check if alpine image is available in Harbor"
fi

# Record installed versions
if [ -f "$VERSIONS_MANIFEST" ]; then
  echo "" >> "$VERSIONS_MANIFEST"
  echo "INSTALLED: $(date -u +%Y-%m-%dT%H:%M:%SZ) on $(hostname)" >> "$VERSIONS_MANIFEST"
  echo "docker-ce installed: $DOCKER_VER" >> "$VERSIONS_MANIFEST"
  echo "containerd.io installed: $CONTAINERD_VER" >> "$VERSIONS_MANIFEST"
fi

log "Run verify-installation.sh to complete post-install verification (C-2.2-3)"
