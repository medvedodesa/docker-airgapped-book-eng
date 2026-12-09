#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

IMAGE_LIST="${1:-images.txt}"
OUTPUT_DIR="${2:-./image-bundle-$(date +%Y%m%d%H%M%S)}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -f "$IMAGE_LIST" ] && fail "Image list not found: $IMAGE_LIST (one image:tag per line)"

mkdir -p "$OUTPUT_DIR"

log "=== Docker Image Export ==="
log "Image list: $IMAGE_LIST"
log "Output:     $OUTPUT_DIR"

IMAGES=()
while IFS= read -r line; do
  line="${line%%#*}"  # strip comments
  line="${line// /}"  # strip spaces
  [ -z "$line" ] && continue
  IMAGES+=("$line")
done < "$IMAGE_LIST"

log "Images to export: ${#IMAGES[@]}"

# Pull all images first to ensure they exist locally
MISSING=0
for image in "${IMAGES[@]}"; do
  if ! docker image inspect "$image" &>/dev/null 2>&1; then
    log "Pulling: $image"
    if ! docker pull "$image" 2>/dev/null; then
      warn "Could not pull: $image"
      ((MISSING++))
    fi
  else
    log "Already present: $image"
  fi
done
[ "$MISSING" -gt 0 ] && warn "$MISSING image(s) could not be pulled — they will be missing from bundle"

# Export all images into a single archive to maximize layer sharing
ARCHIVE="${OUTPUT_DIR}/images-$(date +%Y%m%d%H%M%S).tar"
log "Saving images to archive (sharing common layers)..."
docker save "${IMAGES[@]}" -o "$ARCHIVE"

# Compress
log "Compressing archive..."
gzip -f "$ARCHIVE"
ARCHIVE="${ARCHIVE}.gz"

# Compute checksum
log "Computing checksums..."
pushd "$OUTPUT_DIR" > /dev/null
sha256sum "$(basename "$ARCHIVE")" > SHA256SUMS
popd > /dev/null

# Save image list with digests
MANIFEST="${OUTPUT_DIR}/image-manifest.txt"
{
  echo "Image Export Manifest"
  echo "Exported: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Source host: $(hostname)"
  echo ""
  echo "Images:"
  for image in "${IMAGES[@]}"; do
    DIGEST=$(docker image inspect "$image" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "unavailable")
    echo "  $image  sha256digest=$DIGEST"
  done
} > "$MANIFEST"

ARCHIVE_SIZE=$(du -sh "$ARCHIVE" | awk '{print $1}')

echo ""
echo -e "${GREEN}=== Export Complete ===${NC}"
echo "Archive: $ARCHIVE  ($ARCHIVE_SIZE)"
echo "Images:  ${#IMAGES[@]}"
echo ""
echo "Transfer procedure:"
echo "  1. Verify: sha256sum -c $OUTPUT_DIR/SHA256SUMS"
echo "  2. Transfer $OUTPUT_DIR to air-gapped enclave via inspection zone"
echo "  3. On destination: run import-images.sh $OUTPUT_DIR"
