#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

IMAGE_REF="${1:-}"
SEVERITY="${SEVERITY:-CRITICAL,HIGH}"
TRIVY_DB_DIR="${TRIVY_DB_DIR:-/var/lib/trivy}"
REPORT_DIR="${REPORT_DIR:-.}"
EXIT_ON_CRITICAL="${EXIT_ON_CRITICAL:-1}"
EXIT_ON_HIGH="${EXIT_ON_HIGH:-0}"

usage() {
  echo "Usage: $0 <image-reference>"
  echo "  SEVERITY:         comma-separated severity levels (default: CRITICAL,HIGH)"
  echo "  TRIVY_DB_DIR:     path to Trivy DB cache (default: /var/lib/trivy)"
  echo "  EXIT_ON_CRITICAL: exit 1 if Critical CVEs found (default: 1)"
  echo "  EXIT_ON_HIGH:     exit 2 if High CVEs found (default: 0)"
  exit 1
}

[ -z "$IMAGE_REF" ] && usage
command -v trivy &>/dev/null || { echo -e "${RED}[ERROR]${NC} trivy not found"; exit 1; }

REPORT_FILE="$REPORT_DIR/scan-$(echo "$IMAGE_REF" | tr '/:' '--')-$(date +%Y%m%d%H%M%S).txt"

echo "=== Trivy Image Scan ==="
echo "Image:    $IMAGE_REF"
echo "Severity: $SEVERITY"
echo "DB dir:   $TRIVY_DB_DIR"
echo "Date:     $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Run Trivy scan
TRIVY_OPTS=(
  image
  --cache-dir "$TRIVY_DB_DIR"
  --severity "$SEVERITY"
  --format table
  --no-progress
  --skip-update
)

# Add offline mode if no internet (air-gapped)
if ! curl -sk --max-time 2 "https://ghcr.io" &>/dev/null 2>&1; then
  TRIVY_OPTS+=(--offline-scan)
fi

SCAN_OUTPUT=$(trivy "${TRIVY_OPTS[@]}" "$IMAGE_REF" 2>&1) || SCAN_EXIT=$?

echo "$SCAN_OUTPUT" | tee "$REPORT_FILE"

# Count findings by severity
CRITICAL_COUNT=$(echo "$SCAN_OUTPUT" | grep -c "CRITICAL" 2>/dev/null || echo "0")
HIGH_COUNT=$(echo "$SCAN_OUTPUT" | grep -c "HIGH" 2>/dev/null || echo "0")

# Subtract header lines that contain severity labels
CRITICAL_ACTUAL=$(echo "$SCAN_OUTPUT" | grep -v "^Total\|Severity" | grep -c "CRITICAL" 2>/dev/null || echo "0")
HIGH_ACTUAL=$(echo "$SCAN_OUTPUT" | grep -v "^Total\|Severity" | grep -c "HIGH" 2>/dev/null || echo "0")

echo ""
echo "=== Scan Summary ==="
echo "Image: $IMAGE_REF"
echo "Critical CVEs: $CRITICAL_COUNT"
echo "High CVEs:     $HIGH_COUNT"
echo "Report: $REPORT_FILE"

if [ "$CRITICAL_COUNT" -gt 0 ] && [ "$EXIT_ON_CRITICAL" = "1" ]; then
  echo -e "${RED}[FAIL]${NC} $CRITICAL_COUNT Critical CVE(s) found — deployment blocked"
  echo "       Update vulnerable packages before deployment (C-4.4-2)"
  exit 1
elif [ "$HIGH_COUNT" -gt 0 ] && [ "$EXIT_ON_HIGH" = "1" ]; then
  echo -e "${YELLOW}[WARN]${NC} $HIGH_COUNT High CVE(s) found"
  exit 2
elif [ "$CRITICAL_COUNT" -eq 0 ] && [ "$HIGH_COUNT" -eq 0 ]; then
  echo -e "${GREEN}[PASS]${NC} No Critical or High CVEs found"
  exit 0
else
  echo -e "${YELLOW}[WARN]${NC} Vulnerabilities found — review report"
  exit 0
fi
