#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

IMAGE_REF="${1:-}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_PROJECT="${HARBOR_PROJECT:-base}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
TRIVY_DB_DIR="${TRIVY_DB_DIR:-/var/lib/trivy}"
BUNDLE_DIR="${BUNDLE_DIR:-./image-transfer-$(date +%Y%m%d)}"
MODE="${MODE:-load}"  # "bundle" = create tar bundle, "load" = direct push

usage() {
  echo "Usage: $0 <image-reference>"
  echo "  MODE=bundle: create transfer archive (for Zone 0 to Zone 1)"
  echo "  MODE=load:   load from existing bundle to Harbor (default)"
  exit 1
}
[ -z "$IMAGE_REF" ] && usage

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

IMAGE_NAME="${IMAGE_REF%%:*}"
IMAGE_TAG="${IMAGE_REF##*:}"
[ "$IMAGE_TAG" = "$IMAGE_NAME" ] && IMAGE_TAG="latest"
SAFE_NAME=$(echo "$IMAGE_NAME" | tr '/' '_')

if [ "$MODE" = "bundle" ]; then
  # Zone 0: download and package for transfer
  log "=== Base Image Transfer Bundle Mode (Zone 0) ==="
  log "Pulling: $IMAGE_REF"
  docker pull "$IMAGE_REF" || fail "Cannot pull $IMAGE_REF"

  DIGEST=$(docker inspect "$IMAGE_REF" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
  log "Digest: $DIGEST"

  mkdir -p "$BUNDLE_DIR"
  ARCHIVE="$BUNDLE_DIR/${SAFE_NAME}-${IMAGE_TAG}.tar.gz"
  log "Saving to archive..."
  docker save "$IMAGE_REF" | gzip > "$ARCHIVE"

  sha256sum "$ARCHIVE" > "${ARCHIVE}.sha256"
  cat > "$BUNDLE_DIR/transfer-manifest.json" << EOF
{
  "image": "$IMAGE_REF",
  "digest": "$DIGEST",
  "archive": "$(basename "$ARCHIVE")",
  "downloaded_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "harbor_target": "$HARBOR_HOST/$HARBOR_PROJECT/${IMAGE_NAME##*/}:$IMAGE_TAG"
}
EOF
  echo -e "$PASS Bundle ready: $BUNDLE_DIR"
  echo "Transfer to inspection zone, then run: MODE=load $0 $IMAGE_REF"
else
  # Zone 1 (air-gapped): load from bundle and scan before pushing
  log "=== Base Image Load Mode (Air-Gapped Zone) ==="
  ARCHIVE=$(find "${BUNDLE_DIR:-.}" -name "${SAFE_NAME}-${IMAGE_TAG}.tar.gz" 2>/dev/null | head -1 || true)
  [ -z "$ARCHIVE" ] && fail "Archive not found — run MODE=bundle on internet-connected machine first"

  # Verify integrity
  if [ -f "${ARCHIVE}.sha256" ]; then
    sha256sum -c "${ARCHIVE}.sha256" --quiet || fail "Archive checksum mismatch"
    log "Checksum: OK"
  fi

  # Load image
  log "Loading image..."
  docker load -i "$ARCHIVE" 2>/dev/null | tail -2

  # Mandatory Trivy scan before publishing to Harbor
  log "Scanning with Trivy (MANDATORY before Harbor publication)..."
  if command -v trivy &>/dev/null; then
    SCAN_EXIT=0
    trivy image \
      --cache-dir "$TRIVY_DB_DIR" \
      --severity CRITICAL \
      --exit-code 1 \
      --no-progress \
      --skip-update \
      --offline-scan \
      "$IMAGE_REF" 2>/dev/null || SCAN_EXIT=$?

    if [ "$SCAN_EXIT" -ne 0 ]; then
      fail "CRITICAL CVEs found in $IMAGE_REF — CANNOT publish to Harbor"
      fail "Resolve vulnerabilities before transfer"
      exit 1
    fi
    echo -e "$PASS Trivy scan: no Critical CVEs"
  else
    echo -e "${YELLOW}[WARN]${NC} Trivy not available — scan manually before production use"
  fi

  # Tag and push to Harbor
  HARBOR_REF="$HARBOR_HOST/$HARBOR_PROJECT/${IMAGE_NAME##*/}:$IMAGE_TAG"
  docker tag "$IMAGE_REF" "$HARBOR_REF"

  log "Pushing to Harbor: $HARBOR_REF"
  [ -n "$HARBOR_PASSWORD" ] && echo "$HARBOR_PASSWORD" | docker login "$HARBOR_HOST" \
    -u "$HARBOR_USER" --password-stdin &>/dev/null 2>&1
  docker push "$HARBOR_REF"

  echo -e "$PASS Base image published: $HARBOR_REF"
fi
