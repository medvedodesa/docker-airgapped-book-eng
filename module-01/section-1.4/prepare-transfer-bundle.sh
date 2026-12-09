#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DATE=$(date +%Y%m%d%H%M%S)
SOURCE_DIR="${1:-}"
OUTPUT_DIR="${2:-.}"
BUNDLE_NAME="transfer-bundle-${BUNDLE_DATE}"

usage() {
  echo "Usage: $0 <source-directory> [output-directory]"
  echo "  Assembles a transfer bundle for air-gap media transfer."
  echo "  Run on the internet-connected (Zone 0) machine."
  exit 1
}

[ -z "$SOURCE_DIR" ] && usage
[ ! -d "$SOURCE_DIR" ] && { echo -e "${RED}[ERROR]${NC} Source directory not found: $SOURCE_DIR"; exit 1; }

mkdir -p "$OUTPUT_DIR"
STAGING=$(mktemp -d)
trap 'rm -rf "$STAGING"' EXIT

echo -e "${GREEN}[INFO]${NC} Assembling transfer bundle: $BUNDLE_NAME"
echo -e "${GREEN}[INFO]${NC} Source: $SOURCE_DIR"

# Copy content
cp -a "$SOURCE_DIR/." "$STAGING/"

# SHA256SUMS
echo -e "${GREEN}[INFO]${NC} Computing checksums..."
pushd "$STAGING" > /dev/null
find . -type f ! -name "SHA256SUMS" ! -name "MANIFEST.json" -print0 | \
  sort -z | xargs -0 sha256sum > SHA256SUMS
FILE_COUNT=$(wc -l < SHA256SUMS)

# Manifest with metadata for audit trail
OS_INFO=$(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"' || uname -s)
cat > MANIFEST.json << EOF
{
  "bundle_name": "$BUNDLE_NAME",
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "created_by": "$(whoami)@$(hostname)",
  "source_host_os": "$OS_INFO",
  "source_host_kernel": "$(uname -r)",
  "file_count": $FILE_COUNT,
  "purpose": "air-gap-transfer",
  "integrity_file": "SHA256SUMS",
  "transfer_instruction": "Verify SHA256SUMS on source before and on destination after transfer"
}
EOF

popd > /dev/null

# Package
ARCHIVE="${OUTPUT_DIR}/${BUNDLE_NAME}.tar.gz"
echo -e "${GREEN}[INFO]${NC} Creating archive..."
tar -czf "$ARCHIVE" -C "$(dirname "$STAGING")" "$(basename "$STAGING")" \
  --transform "s|$(basename "$STAGING")|$BUNDLE_NAME|"

# Compute archive checksum
sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256"
ARCHIVE_HASH=$(awk '{print $1}' "${ARCHIVE}.sha256")
ARCHIVE_SIZE=$(du -sh "$ARCHIVE" | awk '{print $1}')

echo ""
echo -e "${GREEN}=== Bundle Ready ===${NC}"
echo "Archive:       $ARCHIVE  ($ARCHIVE_SIZE)"
echo "Checksum file: ${ARCHIVE}.sha256"
echo "SHA-256:       $ARCHIVE_HASH"
echo "Files bundled: $FILE_COUNT"
echo ""
echo -e "${YELLOW}Transfer procedure:${NC}"
echo "  1. Record SHA-256: $ARCHIVE_HASH"
echo "  2. Copy both files to removable media via inspection zone"
echo "  3. On destination: sha256sum -c ${BUNDLE_NAME}.tar.gz.sha256"
echo "  4. Extract: tar -xzf ${BUNDLE_NAME}.tar.gz"
echo "  5. Run verify-bundle.sh inside the extracted directory"
echo ""
echo "Artifact for C-1.4-2: bundle name, date, SHA-256 hash, operator name."
