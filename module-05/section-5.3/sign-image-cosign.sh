#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

IMAGE_REF="${1:-}"
VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
COSIGN_KEY="${COSIGN_KEY:-hashivault://cosign-signing-key}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"

usage() {
  echo "Usage: $0 <image-reference>"
  echo "  Signs the image and pushes signature to Harbor."
  echo "  VAULT_TOKEN must be set."
  exit 1
}

[ -z "$IMAGE_REF" ] && usage
[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
command -v cosign &>/dev/null || { echo -e "${RED}[ERROR]${NC} cosign not found"; exit 1; }

export VAULT_ADDR VAULT_TOKEN

echo "=== Cosign Image Signing ==="
echo "Image: $IMAGE_REF"
echo "Key:   $COSIGN_KEY"
echo "Date:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Verify image exists and get its digest
IMAGE_DIGEST=$(docker inspect --format '{{index .RepoDigests 0}}' "$IMAGE_REF" 2>/dev/null || \
              docker image inspect "$IMAGE_REF" --format '{{.Id}}' 2>/dev/null || \
              cosign triangulate "$IMAGE_REF" 2>/dev/null | head -1 || echo "")

echo ""
echo "Image digest: ${IMAGE_DIGEST:-computing...}"

# Sign the image
echo ""
echo "Signing with Vault Transit key..."
SIGN_OUTPUT=$(cosign sign \
  --key "$COSIGN_KEY" \
  --tlog-upload=false \
  --yes \
  "$IMAGE_REF" 2>&1)

SIGN_EXIT=$?

if [ "$SIGN_EXIT" -eq 0 ]; then
  echo -e "${GREEN}[PASS]${NC} Image signed: $IMAGE_REF"
  echo "$SIGN_OUTPUT"

  # Verify signature was stored in Harbor
  echo ""
  echo "Verifying signature was stored in Harbor..."
  COSIGN_PUBLIC_KEY="${COSIGN_PUBLIC_KEY:-/etc/cosign/cosign.pub}"
  if [ -f "$COSIGN_PUBLIC_KEY" ]; then
    if cosign verify --key "$COSIGN_PUBLIC_KEY" --insecure-ignore-tlog=true "$IMAGE_REF" &>/dev/null 2>&1; then
      echo -e "${GREEN}[PASS]${NC} Signature verified in Harbor registry"
    else
      echo -e "${YELLOW}[WARN]${NC} Signed but signature verification failed — check Harbor storage"
    fi
  fi

  # Log signing event
  LOG_FILE="${SIGNING_LOG:-/var/log/cosign-signing.log}"
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) SIGNED $IMAGE_REF by $(whoami)@$(hostname) key=$COSIGN_KEY" \
    >> "$LOG_FILE" 2>/dev/null || true

else
  echo -e "${RED}[FAIL]${NC} Signing failed (exit $SIGN_EXIT):"
  echo "$SIGN_OUTPUT"
  exit 1
fi
