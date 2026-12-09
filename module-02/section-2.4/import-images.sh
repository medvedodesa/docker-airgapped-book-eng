#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

BUNDLE_DIR="${1:-./image-bundle}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_PROJECT="${HARBOR_PROJECT:-infra}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

log "=== Docker Image Import and Harbor Push ==="
log "Bundle: $BUNDLE_DIR"
log "Harbor: $HARBOR_HOST/$HARBOR_PROJECT"

# Verify checksums first
CHECKSUMS="$BUNDLE_DIR/SHA256SUMS"
if [ -f "$CHECKSUMS" ]; then
  log "Verifying bundle integrity..."
  pushd "$BUNDLE_DIR" > /dev/null
  if sha256sum --check SHA256SUMS --quiet 2>/dev/null; then
    echo -e "$PASS Bundle integrity verified"
  else
    fail "Bundle integrity check FAILED — do not import from corrupted bundle"
  fi
  popd > /dev/null
else
  echo -e "${YELLOW}[WARN]${NC} SHA256SUMS not found — proceeding without integrity check"
fi

# Find and load image archive
ARCHIVE=$(find "$BUNDLE_DIR" -name "*.tar.gz" -o -name "*.tar" 2>/dev/null | grep -v "SHA256SUMS" | head -1 || true)
[ -z "$ARCHIVE" ] && fail "No image archive found in $BUNDLE_DIR"

log "Loading images from: $(basename "$ARCHIVE")"
LOAD_OUTPUT=$(docker load -i "$ARCHIVE" 2>&1)
echo "$LOAD_OUTPUT"

# Extract loaded image references from docker load output
LOADED_IMAGES=$(echo "$LOAD_OUTPUT" | grep "Loaded image" | awk '{print $NF}' || true)

if [ -z "$LOADED_IMAGES" ]; then
  log "Listing loaded images..."
  LOADED_IMAGES=$(docker images --format '{{.Repository}}:{{.Tag}}' | head -20)
fi

# Login to Harbor
if [ -n "$HARBOR_PASSWORD" ]; then
  log "Logging into Harbor..."
  echo "$HARBOR_PASSWORD" | docker login "$HARBOR_HOST" -u "$HARBOR_USER" --password-stdin
fi

# Tag and push each image to Harbor
PUSHED=0; FAILED=0
while IFS= read -r image; do
  [ -z "$image" ] && continue
  # Extract image name and tag, strip existing registry prefix
  IMG_NAME=$(echo "$image" | sed 's|^[^/]*/||' | cut -d: -f1)
  IMG_TAG=$(echo "$image" | cut -d: -f2)
  [ "$IMG_TAG" = "$image" ] && IMG_TAG="latest"

  HARBOR_REF="$HARBOR_HOST/$HARBOR_PROJECT/$IMG_NAME:$IMG_TAG"
  log "Tagging: $image → $HARBOR_REF"
  docker tag "$image" "$HARBOR_REF"

  log "Pushing: $HARBOR_REF"
  if docker push "$HARBOR_REF" 2>&1; then
    echo -e "$PASS Pushed: $HARBOR_REF"
    ((PUSHED++))
  else
    echo -e "$FAIL Failed to push: $HARBOR_REF"
    ((FAILED++))
  fi
done <<< "$LOADED_IMAGES"

echo ""
echo "=== Import Summary ==="
echo "Pushed: $PUSHED | Failed: $FAILED"
[ "$FAILED" -gt 0 ] && exit 1 || exit 0
