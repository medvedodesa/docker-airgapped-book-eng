#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

IMAGE_REF="${1:-}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-cyclonedx-json}"  # cyclonedx-json, cyclonedx-xml, spdx-json
OUTPUT_DIR="${OUTPUT_DIR:-.}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"

usage() {
  echo "Usage: $0 <image-reference>"
  echo "  OUTPUT_FORMAT: cyclonedx-json (default) | cyclonedx-xml | spdx-json | spdx-tag-value"
  echo "  Generates CycloneDX or SPDX SBOM for a container image using Syft."
  exit 1
}
[ -z "$IMAGE_REF" ] && usage

SAFE_NAME=$(echo "$IMAGE_REF" | tr '/: ' '---')
TIMESTAMP=$(date +%Y%m%d%H%M%S)
SBOM_FILE="$OUTPUT_DIR/sbom-${SAFE_NAME}-${TIMESTAMP}"

echo "=== SBOM Generation ==="
echo "Image:   $IMAGE_REF"
echo "Format:  $OUTPUT_FORMAT"
echo "Date:    $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Determine file extension
case "$OUTPUT_FORMAT" in
  cyclonedx-json) EXT=".cdx.json" ;;
  cyclonedx-xml)  EXT=".cdx.xml" ;;
  spdx-json)      EXT=".spdx.json" ;;
  spdx-tag-value) EXT=".spdx" ;;
  *)              EXT=".sbom.json" ;;
esac
SBOM_FILE="${SBOM_FILE}${EXT}"

# Check for Syft
if ! command -v syft &>/dev/null; then
  echo -e "$WARN syft not found — attempting to run via Docker from Harbor"

  if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
    SYFT_IMAGE="$HARBOR_HOST/infra/syft:latest"
    docker pull "$SYFT_IMAGE" &>/dev/null 2>&1 || {
      echo -e "$FAIL syft not available locally or via Harbor"
      echo "Install syft: transfer syft binary to enclave and install to /usr/local/bin/"
      exit 1
    }

    docker run --rm \
      -v /var/run/docker.sock:/var/run/docker.sock \
      -v "$OUTPUT_DIR:/output" \
      "$SYFT_IMAGE" \
      "$IMAGE_REF" \
      -o "$OUTPUT_FORMAT=/output/$(basename "$SBOM_FILE")" 2>/dev/null && \
      echo -e "$PASS SBOM generated via Docker (Syft): $SBOM_FILE" || \
      { echo -e "$FAIL Syft Docker run failed"; exit 1; }
  else
    echo -e "$FAIL Cannot generate SBOM: syft not installed and Docker unavailable"
    exit 1
  fi
else
  # Run Syft directly
  echo "Running Syft..."
  syft "$IMAGE_REF" \
    -o "$OUTPUT_FORMAT=$SBOM_FILE" \
    --scope all-layers \
    2>/dev/null || {
    echo -e "$FAIL Syft failed — check image reference and Docker access"
    exit 1
  }
fi

# Verify SBOM contents
if [ -f "$SBOM_FILE" ]; then
  echo -e "$PASS SBOM file created: $SBOM_FILE"
  SBOM_SIZE=$(du -sh "$SBOM_FILE" | awk '{print $1}')
  echo "Size: $SBOM_SIZE"

  # Parse and validate key fields
  if echo "$OUTPUT_FORMAT" | grep -q "json"; then
    python3 << PYEOF 2>/dev/null || true
import json, sys

try:
    sbom = json.load(open('$SBOM_FILE'))
except:
    print('  Cannot parse SBOM JSON')
    sys.exit(0)

# CycloneDX validation
if 'components' in sbom or 'metadata' in sbom:
    components = sbom.get('components', [])
    metadata = sbom.get('metadata', {})
    component = metadata.get('component', {})
    print(f'  Format:     CycloneDX {sbom.get("specVersion","?")}')
    print(f'  Components: {len(components)} packages')
    print(f'  Image name: {component.get("name","?")}:{component.get("version","?")}')
    print(f'  BOM serial: {sbom.get("serialNumber","?")}')

    # Check for required fields per EU NIS2/ENISA guidance
    has_version = all(c.get('version') for c in components[:10])
    has_purl = all(c.get('purl') for c in components[:10])
    has_hashes = any(c.get('hashes') for c in components[:10])

    print(f'  Versions present: {has_version}')
    print(f'  PURL identifiers: {has_purl}')
    print(f'  Package hashes:   {has_hashes}')

    if len(components) == 0:
        print('  WARNING: No components found — check image accessibility')
    else:
        print(f'  STATUS: SBOM contains {len(components)} components with version data')

# SPDX validation
elif 'packages' in sbom or 'SPDXID' in sbom:
    packages = sbom.get('packages', [])
    print(f'  Format:     SPDX {sbom.get("spdxVersion","?")}')
    print(f'  Packages:   {len(packages)}')
    print(f'  Document:   {sbom.get("name","?")}')
PYEOF
  fi

  # Compute SHA-256 for audit chain
  SHA256=$(sha256sum "$SBOM_FILE" | awk '{print $1}')
  echo ""
  echo "SHA-256: $SHA256"
  echo "$SHA256  $(basename "$SBOM_FILE")" > "${SBOM_FILE}.sha256"

  echo ""
  echo -e "$PASS SBOM generation complete"
  echo "  File:    $SBOM_FILE"
  echo "  Hash:    ${SBOM_FILE}.sha256"
  echo ""
  echo "Pipeline integration (.gitlab-ci.yml):"
  cat << 'PIPELINE'
  generate-sbom:
    stage: post-build
    script:
      - syft ${CI_REGISTRY_IMAGE}:${CI_COMMIT_SHA} -o cyclonedx-json=sbom.cdx.json
    artifacts:
      reports:
        cyclonedx: sbom.cdx.json
      paths: [sbom.cdx.json]
      expire_in: 1 year
PIPELINE
else
  echo -e "$FAIL SBOM file was not created"
  exit 1
fi
