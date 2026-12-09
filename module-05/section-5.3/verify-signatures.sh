#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

IMAGE_REF="${1:-}"
COSIGN_KEY="${COSIGN_KEY:-/etc/cosign/cosign.pub}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"

usage() {
  echo "Usage: $0 <image-reference>"
  echo "  image-reference: e.g., harbor.internal/app/service:v1.2.3"
  echo "  COSIGN_KEY: path to public key or hashivault://key-name (default: $COSIGN_KEY)"
  exit 1
}

[ -z "$IMAGE_REF" ] && usage
command -v cosign &>/dev/null || { echo -e "${RED}[ERROR]${NC} cosign not found"; exit 1; }

echo "=== Image Signature Verification ==="
echo "Image: $IMAGE_REF"
echo "Key:   $COSIGN_KEY"
echo "Date:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Determine key reference
if [[ "$COSIGN_KEY" == hashivault://* ]]; then
  KEY_ARG="--key $COSIGN_KEY"
elif [ -f "$COSIGN_KEY" ]; then
  KEY_ARG="--key $COSIGN_KEY"
else
  echo -e "$FAIL Public key not found: $COSIGN_KEY"
  exit 1
fi

# Run verification
VERIFY_OUTPUT=$(cosign verify \
  $KEY_ARG \
  --insecure-ignore-tlog=true \
  "$IMAGE_REF" 2>&1 || echo "VERIFICATION_FAILED")

if echo "$VERIFY_OUTPUT" | grep -q "VERIFICATION_FAILED\|error\|Error"; then
  echo -e "$FAIL Signature verification FAILED"
  echo "$VERIFY_OUTPUT"
  echo ""
  echo "Possible causes:"
  echo "  - Image was not signed with the expected key"
  echo "  - Image was modified after signing (digest mismatch)"
  echo "  - Signature not present in Harbor"
  exit 1
fi

# Parse verification output
echo "$VERIFY_OUTPUT" | python3 -c "
import json, sys
data = sys.stdin.read()
# Find JSON payload in cosign output
start = data.find('[')
if start >= 0:
    try:
        sigs = json.loads(data[start:data.rfind(']')+1])
        for sig in sigs:
            opt = sig.get('optional', {}) or {}
            print('Signature details:')
            print(f'  Signer:    {opt.get(\"Subject\", sig.get(\"ref\", \"unknown\"))}')
            print(f'  Bundle:    {sig.get(\"bundle\", {}).get(\"Payload\", {}).get(\"integratedTime\", \"N/A\")}')
    except:
        pass
" 2>/dev/null || true

echo ""
echo -e "$PASS Signature valid — image $IMAGE_REF has been signed with authorized key"
echo "     Safe to deploy"
