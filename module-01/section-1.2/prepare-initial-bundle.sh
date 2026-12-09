#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_NAME="initial-bundle-$(date +%Y%m%d%H%M%S)"
BUNDLE_DIR="${1:-./bundle-staging}"
OUTPUT_DIR="${2:-.}"

usage() {
  echo "Usage: $0 <source-dir> [output-dir]"
  echo "  source-dir   directory containing files to bundle"
  echo "  output-dir   where to write the bundle archive (default: current dir)"
  exit 1
}

[ $# -lt 1 ] && usage

if [ ! -d "$BUNDLE_DIR" ]; then
  echo -e "${RED}[ERROR]${NC} Source directory not found: $BUNDLE_DIR"
  exit 1
fi

STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT

echo -e "${GREEN}[INFO]${NC} Preparing transfer bundle from: $BUNDLE_DIR"
echo -e "${GREEN}[INFO]${NC} Bundle name: $BUNDLE_NAME"

# Copy source files preserving structure
cp -a "$BUNDLE_DIR/." "$STAGING/"

# Generate SHA256SUMS for all files
echo -e "${GREEN}[INFO]${NC} Computing SHA-256 checksums..."
pushd "$STAGING" > /dev/null
find . -type f ! -name "SHA256SUMS" ! -name "manifest.json" -print0 | \
  sort -z | xargs -0 sha256sum > SHA256SUMS
echo -e "${GREEN}[PASS]${NC} SHA256SUMS generated ($(wc -l < SHA256SUMS) files)"

# Generate manifest
cat > manifest.json <<EOF
{
  "bundle_name": "$BUNDLE_NAME",
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "created_by": "$(whoami)@$(hostname)",
  "os_version": "$(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"' || uname -s)",
  "kernel_version": "$(uname -r)",
  "file_count": $(find . -type f ! -name "manifest.json" | wc -l),
  "total_size_bytes": $(du -sb . | awk '{print $1}'),
  "transfer_purpose": "initial-deployment",
  "sha256sums_file": "SHA256SUMS"
}
EOF

popd > /dev/null

# Package
ARCHIVE="${OUTPUT_DIR}/${BUNDLE_NAME}.tar.gz"
echo -e "${GREEN}[INFO]${NC} Creating archive: $ARCHIVE"
tar -czf "$ARCHIVE" -C "$(dirname "$STAGING")" "$(basename "$STAGING")"

# Verify the archive
echo -e "${GREEN}[INFO]${NC} Verifying archive integrity..."
MEMBER_COUNT=$(tar -tzf "$ARCHIVE" | wc -l)
echo -e "${GREEN}[PASS]${NC} Archive contains $MEMBER_COUNT entries"

# Compute checksum of the archive itself
sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256"
BUNDLE_HASH=$(cat "${ARCHIVE}.sha256" | awk '{print $1}')

echo ""
echo -e "${GREEN}=== Bundle Ready ===${NC}"
echo "Archive:  $ARCHIVE"
echo "Checksum: ${ARCHIVE}.sha256"
echo "SHA-256:  $BUNDLE_HASH"
echo ""
echo -e "${YELLOW}[ACTION]${NC} Transfer both files to inspection zone:"
echo "  1. ${BUNDLE_NAME}.tar.gz"
echo "  2. ${BUNDLE_NAME}.tar.gz.sha256"
echo "  Verify checksum before and after physical transfer."
