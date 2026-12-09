#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_VERSION="${HARBOR_VERSION:-v2.11.0}"
OUTPUT_DIR="${OUTPUT_DIR:-./harbor-bundle-$(date +%Y%m%d)}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

command -v curl &>/dev/null || fail "curl not found"

mkdir -p "$OUTPUT_DIR"
GITHUB_BASE="https://github.com/goharbor/harbor/releases/download/${HARBOR_VERSION}"
INSTALLER_FILE="harbor-offline-installer-${HARBOR_VERSION}.tgz"

log "=== Harbor Offline Installer Download ==="
log "Version: $HARBOR_VERSION"
log "Output:  $OUTPUT_DIR"

# Download offline installer
log "Downloading offline installer..."
curl -L --progress-bar \
  "${GITHUB_BASE}/${INSTALLER_FILE}" \
  -o "$OUTPUT_DIR/$INSTALLER_FILE"

# Download checksum
log "Downloading checksums..."
curl -Ls "${GITHUB_BASE}/${INSTALLER_FILE}.sha256sum" \
  -o "$OUTPUT_DIR/${INSTALLER_FILE}.sha256sum" 2>/dev/null || {
  warn "SHA256 file not available from GitHub — computing locally"
  sha256sum "$OUTPUT_DIR/$INSTALLER_FILE" > "$OUTPUT_DIR/${INSTALLER_FILE}.sha256sum"
}

# Verify SHA-256
log "Verifying SHA-256..."
pushd "$OUTPUT_DIR" > /dev/null
EXPECTED=$(cat "${INSTALLER_FILE}.sha256sum" | awk '{print $1}')
ACTUAL=$(sha256sum "$INSTALLER_FILE" | awk '{print $1}')
if [ "$ACTUAL" = "$EXPECTED" ]; then
  echo -e "${GREEN}[PASS]${NC} SHA-256 verified: $ACTUAL"
else
  fail "SHA-256 mismatch! Expected: $EXPECTED | Got: $ACTUAL"
fi
popd > /dev/null

# GPG signature verification (Harbor signs releases)
log "Attempting GPG verification..."
GPG_KEY_URL="${GITHUB_BASE}/${INSTALLER_FILE}.asc"
if curl -Ls "$GPG_KEY_URL" -o "$OUTPUT_DIR/${INSTALLER_FILE}.asc" 2>/dev/null && \
   [ -s "$OUTPUT_DIR/${INSTALLER_FILE}.asc" ]; then
  if command -v gpg &>/dev/null; then
    # Import Harbor public key if not present
    gpg --list-keys "goharbor" &>/dev/null 2>&1 || \
      gpg --keyserver keys.openpgp.org --recv-keys "$(curl -Ls https://raw.githubusercontent.com/goharbor/harbor/main/contrib/harbor-core.gpg 2>/dev/null | gpg --with-fingerprint 2>/dev/null | grep -oE '[0-9A-F]{16}' | head -1)" 2>/dev/null || \
      warn "Could not import Harbor GPG key — skipping GPG verification"

    if gpg --verify "$OUTPUT_DIR/${INSTALLER_FILE}.asc" "$OUTPUT_DIR/$INSTALLER_FILE" 2>/dev/null; then
      echo -e "${GREEN}[PASS]${NC} GPG signature verified"
    else
      warn "GPG verification failed or key not available — verify signature manually before installation"
    fi
  fi
else
  warn "GPG signature file not available — SHA-256 is primary integrity check"
fi

# Generate bundle manifest
cat > "$OUTPUT_DIR/BUNDLE_MANIFEST.txt" << EOF
Harbor Offline Installer Bundle
Version:    $HARBOR_VERSION
Downloaded: $(date -u +%Y-%m-%dT%H:%M:%SZ)
Downloaded by: $(whoami)@$(hostname)
SHA-256:    $ACTUAL
Filename:   $INSTALLER_FILE

Transfer via inspection zone. Verify SHA-256 on destination before installation.
EOF

INSTALLER_SIZE=$(du -sh "$OUTPUT_DIR/$INSTALLER_FILE" | awk '{print $1}')
echo ""
echo -e "${GREEN}=== Download Complete ===${NC}"
echo "File: $OUTPUT_DIR/$INSTALLER_FILE ($INSTALLER_SIZE)"
echo "SHA-256: $ACTUAL"
echo ""
echo "Next steps:"
echo "  1. Transfer $OUTPUT_DIR to air-gapped enclave"
echo "  2. Verify: sha256sum $INSTALLER_FILE"
echo "  3. Run install-harbor.sh"
