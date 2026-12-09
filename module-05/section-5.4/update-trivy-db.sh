#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

MODE="${1:-download}"  # download (internet machine) or install (air-gapped)
DB_BUNDLE_DIR="${DB_BUNDLE_DIR:-./trivy-db-bundle}"
TRIVY_CACHE_DIR="${TRIVY_CACHE_DIR:-/var/lib/trivy}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

case "$MODE" in
  download)
    log "=== Trivy DB Download (Internet-Connected Machine) ==="
    command -v trivy &>/dev/null || fail "trivy not found"

    mkdir -p "$DB_BUNDLE_DIR"
    DB_DATE=$(date +%Y%m%d)

    # Download using trivy's built-in DB pull
    log "Downloading Trivy vulnerability database..."
    trivy image --download-db-only --cache-dir "$DB_BUNDLE_DIR/trivy-cache" 2>/dev/null || {
      # Alternative: pull as OCI artifact using oras
      if command -v oras &>/dev/null; then
        log "Trying oras pull..."
        oras pull "ghcr.io/aquasecurity/trivy-db:2" \
          --output "$DB_BUNDLE_DIR/trivy-db-oci" 2>/dev/null || fail "oras pull failed"
      else
        fail "Cannot download Trivy DB — install trivy or oras"
      fi
    }

    # Record DB metadata
    DB_VERSION=$(trivy --cache-dir "$DB_BUNDLE_DIR/trivy-cache" version 2>/dev/null | \
      grep "DB Schema\|VulnerabilityDB" | head -2 || echo "version unknown")

    cat > "$DB_BUNDLE_DIR/db-metadata.json" << EOF
{
  "downloaded_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "downloaded_by": "$(whoami)@$(hostname)",
  "db_info": "$DB_VERSION",
  "bundle_date": "$DB_DATE"
}
EOF

    # Compute checksums
    log "Computing checksums..."
    find "$DB_BUNDLE_DIR" -type f ! -name "SHA256SUMS" -print0 | \
      sort -z | xargs -0 sha256sum > "$DB_BUNDLE_DIR/SHA256SUMS"

    DB_SIZE=$(du -sh "$DB_BUNDLE_DIR" | awk '{print $1}')
    log ""
    echo -e "${GREEN}=== DB Bundle Ready ===${NC}"
    echo "Location: $DB_BUNDLE_DIR ($DB_SIZE)"
    echo "Date: $DB_DATE"
    echo "Transfer to air-gapped enclave and run: $0 install"
    ;;

  install)
    log "=== Trivy DB Install (Air-Gapped Machine) ==="

    [ ! -d "$DB_BUNDLE_DIR" ] && fail "Bundle directory not found: $DB_BUNDLE_DIR"

    # Verify integrity
    if [ -f "$DB_BUNDLE_DIR/SHA256SUMS" ]; then
      log "Verifying bundle integrity..."
      pushd "$DB_BUNDLE_DIR" > /dev/null
      sha256sum --check SHA256SUMS --quiet || fail "Bundle integrity check FAILED"
      popd > /dev/null
      log "Integrity: OK"
    fi

    # Install DB to Trivy cache
    mkdir -p "$TRIVY_CACHE_DIR"
    log "Installing Trivy DB to: $TRIVY_CACHE_DIR"

    if [ -d "$DB_BUNDLE_DIR/trivy-cache" ]; then
      cp -a "$DB_BUNDLE_DIR/trivy-cache/." "$TRIVY_CACHE_DIR/"
      log "DB installed from cache directory"
    elif [ -d "$DB_BUNDLE_DIR/trivy-db-oci" ]; then
      cp -a "$DB_BUNDLE_DIR/trivy-db-oci/." "$TRIVY_CACHE_DIR/"
      log "DB installed from OCI artifact"
    else
      fail "No recognized DB format in $DB_BUNDLE_DIR"
    fi

    # Record update in audit log
    METADATA="$DB_BUNDLE_DIR/db-metadata.json"
    DB_DATE="unknown"
    [ -f "$METADATA" ] && DB_DATE=$(python3 -c "
import json
print(json.load(open('$METADATA')).get('downloaded_at', 'unknown'))
" 2>/dev/null || echo "unknown")

    echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) TRIVY_DB_UPDATED bundle_date=$DB_DATE installed_by=$(whoami)@$(hostname)" \
      >> /var/log/trivy-db-updates.log 2>/dev/null || true

    # Verify Trivy can use the DB
    if command -v trivy &>/dev/null; then
      DB_VERSION=$(trivy --cache-dir "$TRIVY_CACHE_DIR" version 2>/dev/null | \
        grep -E "VulnerabilityDB|DB Schema" || echo "")
      [ -n "$DB_VERSION" ] && log "Installed DB: $DB_VERSION"
    fi

    echo -e "${GREEN}[PASS]${NC} Trivy DB updated. Run scan-image.sh with --skip-update flag."
    ;;

  *)
    fail "Unknown mode: $MODE. Use 'download' or 'install'"
    ;;
esac
