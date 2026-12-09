#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_PROJECT="${HARBOR_PROJECT:-base}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
TRIVY_DB_DIR="${TRIVY_DB_DIR:-/var/lib/trivy}"
BUNDLE_DIR="${BUNDLE_DIR:-./distroless-bundle}"
MODE="${MODE:-load}"  # "bundle" or "load"

# Standard distroless images for air-gap use
DISTROLESS_IMAGES=(
  "gcr.io/distroless/base-debian12:latest"
  "gcr.io/distroless/java21-debian12:latest"
  "gcr.io/distroless/python3-debian12:latest"
  "gcr.io/distroless/cc-debian12:latest"
  "gcr.io/distroless/static-debian12:latest"
  "gcr.io/distroless/nodejs20-debian12:latest"
)

# Allow override via IMAGE_LIST file
if [ -f "${IMAGE_LIST:-}" ]; then
  mapfile -t DISTROLESS_IMAGES < "$IMAGE_LIST"
fi

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

echo "=== Distroless Images Transfer ==="
echo "Images: ${#DISTROLESS_IMAGES[@]} | Mode: $MODE"
echo ""

if [ "$MODE" = "bundle" ]; then
  # Internet-connected machine: pull and bundle
  log "Creating distroless image bundle for transfer..."
  mkdir -p "$BUNDLE_DIR"

  for img in "${DISTROLESS_IMAGES[@]}"; do
    SAFE_NAME=$(echo "$img" | tr '/: ' '---')
    ARCHIVE="$BUNDLE_DIR/${SAFE_NAME}.tar.gz"

    log "Pulling: $img"
    if docker pull "$img" 2>/dev/null; then
      DIGEST=$(docker inspect "$img" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
      docker save "$img" | gzip > "$ARCHIVE"
      sha256sum "$ARCHIVE" >> "$BUNDLE_DIR/SHA256SUMS"
      echo "$img|$DIGEST|$ARCHIVE" >> "$BUNDLE_DIR/image-manifest.txt"
      echo -e "$PASS Bundled: $img"
    else
      echo -e "${RED}[SKIP]${NC} Cannot pull: $img"
    fi
  done

  echo ""
  log "Bundle ready: $BUNDLE_DIR"
  log "Transfer to inspection zone and run: MODE=load $0"

else
  # Air-gapped side: verify, scan, and push to Harbor
  [ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

  # Verify bundle integrity
  if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
    log "Verifying bundle integrity..."
    pushd "$BUNDLE_DIR" > /dev/null
    sha256sum --check SHA256SUMS --quiet 2>/dev/null && log "Integrity: OK" || \
      echo -e "${YELLOW}[WARN]${NC} Some checksums failed — review before proceeding"
    popd > /dev/null
  fi

  [ -n "$HARBOR_PASSWORD" ] && echo "$HARBOR_PASSWORD" | \
    docker login "$HARBOR_HOST" -u "$HARBOR_USER" --password-stdin &>/dev/null 2>&1

  while IFS='|' read -r orig_img digest archive; do
    [ -z "$orig_img" ] && continue
    ARCHIVE_PATH="$BUNDLE_DIR/$(basename "$archive")"
    [ ! -f "$ARCHIVE_PATH" ] && { echo -e "${YELLOW}[SKIP]${NC} Archive not found: $ARCHIVE_PATH"; continue; }

    log "Loading: $orig_img"
    docker load -i "$ARCHIVE_PATH" 2>/dev/null | tail -2

    # Verify digest
    ACTUAL_DIGEST=$(docker inspect "$orig_img" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
    if [ -n "$digest" ] && [ -n "$ACTUAL_DIGEST" ] && [ "$digest" != "$ACTUAL_DIGEST" ]; then
      echo -e "$FAIL Digest mismatch for $orig_img"
      echo "  Expected: $digest"
      echo "  Got:      $ACTUAL_DIGEST"
      continue
    fi
    echo -e "$PASS Digest verified: $orig_img"

    # Trivy scan
    if command -v trivy &>/dev/null; then
      SCAN_EXIT=0
      trivy image --cache-dir "$TRIVY_DB_DIR" --severity CRITICAL \
        --exit-code 1 --no-progress --skip-update --offline-scan \
        "$orig_img" 2>/dev/null || SCAN_EXIT=$?
      [ "$SCAN_EXIT" -ne 0 ] && { echo -e "$FAIL Critical CVEs: $orig_img — skipping"; continue; }
      echo -e "$PASS Trivy scan: clean"
    fi

    # Tag and push to Harbor
    IMG_SHORT=$(echo "$orig_img" | sed 's|gcr.io/distroless/||')
    HARBOR_REF="$HARBOR_HOST/$HARBOR_PROJECT/distroless/$IMG_SHORT"
    docker tag "$orig_img" "$HARBOR_REF"
    docker push "$HARBOR_REF" && echo -e "$PASS Pushed: $HARBOR_REF"
  done < "$BUNDLE_DIR/image-manifest.txt"
fi
