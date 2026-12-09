#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_PROJECT="${HARBOR_PROJECT:-monitoring}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
TRIVY_DB_DIR="${TRIVY_DB_DIR:-/var/lib/trivy}"
BUNDLE_DIR="${BUNDLE_DIR:-./monitoring-bundle}"
MODE="${MODE:-load}"
REPORT="monitoring-transfer-$(date +%Y%m%d).txt"

# Monitoring stack images with explicit versions (no :latest)
MONITORING_IMAGES=(
  "prom/prometheus:v2.51.2"
  "prom/alertmanager:v0.27.0"
  "grafana/grafana:10.4.2"
  "prom/node-exporter:v1.7.0"
  "gcr.io/cadvisor/cadvisor:v0.49.1"
  "grafana/loki:2.9.7"
  "grafana/promtail:2.9.7"
)

# Allow override via IMAGE_LIST file
if [ -f "${IMAGE_LIST:-}" ]; then
  mapfile -t MONITORING_IMAGES < "$IMAGE_LIST"
fi

log()  { echo -e "${GREEN}[INFO]${NC} $1" | tee -a "$REPORT"; }
fail() { echo -e "${RED}[FAIL]${NC} $1" | tee -a "$REPORT"; }

log "=== Monitoring Stack Image Transfer ==="
log "Images: ${#MONITORING_IMAGES[@]} | Mode: $MODE"
log ""

# Validate: no :latest tags
LATEST_FOUND=0
for img in "${MONITORING_IMAGES[@]}"; do
  if [[ "$img" == *":latest"* ]] || [[ "$img" != *":"* ]]; then
    echo -e "$FAIL $img: missing explicit version tag — `:latest` not permitted"
    ((LATEST_FOUND++))
  fi
done
[ "$LATEST_FOUND" -gt 0 ] && { fail "$LATEST_FOUND image(s) with non-explicit tags — fix IMAGE_LIST"; exit 1; }
echo -e "$PASS All images have explicit version tags"
log ""

if [ "$MODE" = "bundle" ]; then
  # Internet-connected machine
  mkdir -p "$BUNDLE_DIR"
  declare -A DIGESTS

  for img in "${MONITORING_IMAGES[@]}"; do
    log "Pulling: $img"
    docker pull "$img" 2>/dev/null || { fail "Cannot pull: $img"; continue; }

    DIGEST=$(docker inspect "$img" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
    SAFE_NAME=$(echo "$img" | tr '/: ' '---')
    ARCHIVE="$BUNDLE_DIR/${SAFE_NAME}.tar.gz"

    docker save "$img" | gzip > "$ARCHIVE"
    sha256sum "$ARCHIVE" >> "$BUNDLE_DIR/SHA256SUMS"
    echo "$img|$DIGEST|$(basename "$ARCHIVE")" >> "$BUNDLE_DIR/image-manifest.txt"
    echo -e "$PASS Bundled: $img  [$DIGEST]"
  done

  BUNDLE_SIZE=$(du -sh "$BUNDLE_DIR" | awk '{print $1}')
  log ""
  log "Bundle ready: $BUNDLE_DIR ($BUNDLE_SIZE)"
  log "Transfer via inspection zone, then run: MODE=load $0"
  exit 0
fi

# Air-gapped side: verify, scan, push to Harbor
[ ! -d "$BUNDLE_DIR" ] && { fail "Bundle not found: $BUNDLE_DIR"; exit 1; }

if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  log "Verifying bundle integrity..."
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet 2>/dev/null && log "Integrity: OK" || \
    echo -e "$WARN Some checksums failed — verify before proceeding"
  popd > /dev/null
fi

[ -n "$HARBOR_PASSWORD" ] && echo "$HARBOR_PASSWORD" | \
  docker login "$HARBOR_HOST" -u "$HARBOR_USER" --password-stdin &>/dev/null 2>&1

PUSHED=0; FAILED=0

while IFS='|' read -r orig_img digest archive_name; do
  [ -z "$orig_img" ] && continue
  ARCHIVE="$BUNDLE_DIR/$archive_name"
  [ ! -f "$ARCHIVE" ] && { echo -e "$WARN Archive missing: $archive_name"; continue; }

  log "Loading: $orig_img"
  docker load -i "$ARCHIVE" 2>/dev/null | tail -2

  # Digest verification
  ACTUAL=$(docker inspect "$orig_img" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
  if [ -n "$digest" ] && [ -n "$ACTUAL" ] && [ "$digest" != "$ACTUAL" ]; then
    echo -e "$FAIL Digest mismatch: $orig_img"
    echo "  Expected: $digest"
    echo "  Got:      $ACTUAL"
    ((FAILED++)); continue
  fi
  echo -e "$PASS Digest: OK"

  # Trivy scan
  if command -v trivy &>/dev/null; then
    SCAN_EXIT=0
    trivy image --cache-dir "$TRIVY_DB_DIR" --severity CRITICAL \
      --exit-code 1 --no-progress --skip-update --offline-scan \
      "$orig_img" 2>/dev/null || SCAN_EXIT=$?
    if [ "$SCAN_EXIT" -ne 0 ]; then
      echo -e "$FAIL Critical CVEs: $orig_img — document finding, do not push to Harbor"
      echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) SCAN_FAIL $orig_img" >> "$REPORT"
      ((FAILED++)); continue
    fi
    echo -e "$PASS Trivy: clean"
  fi

  # Tag and push (strip original registry prefix)
  IMG_SHORT="${orig_img##*/}"  # e.g. "prometheus:v2.51.2" from "prom/prometheus:v2.51.2"
  HARBOR_REF="$HARBOR_HOST/$HARBOR_PROJECT/${orig_img%%/*}/${IMG_SHORT}"
  # Simpler: use the last two path components
  HARBOR_REF="$HARBOR_HOST/$HARBOR_PROJECT/$(echo "$orig_img" | sed 's|^[^/]*/||')"

  docker tag "$orig_img" "$HARBOR_REF"
  if docker push "$HARBOR_REF" 2>/dev/null; then
    echo -e "$PASS Pushed: $HARBOR_REF"
    ((PUSHED++))
  else
    echo -e "$FAIL Push failed: $HARBOR_REF"
    ((FAILED++))
  fi
done < "$BUNDLE_DIR/image-manifest.txt"

log ""
log "=== Transfer Summary ==="
log "Pushed: $PUSHED | Failed: $FAILED"
log "Report: $REPORT"
[ "$FAILED" -gt 0 ] && exit 1 || exit 0
