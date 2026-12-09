#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

DOCKERFILE="${DOCKERFILE:-Dockerfile}"
IMAGE_TAG="${1:-myapp:latest}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
SECRET_PATH="${SECRET_PATH:-}"  # e.g. "secret/data/build-secrets"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

# Ensure DOCKER_BUILDKIT is enabled
export DOCKER_BUILDKIT=1

log "=== Docker Build with BuildKit Secrets ==="
log "Image: $IMAGE_TAG"
log "Secrets: NOT stored in image layers"

# Create temp secrets directory
SECRETS_DIR=$(mktemp -d)
trap 'rm -rf "$SECRETS_DIR"' EXIT
chmod 700 "$SECRETS_DIR"

BUILD_ARGS=()

# Method 1: Vault-sourced secrets
if [ -n "$VAULT_TOKEN" ] && [ -n "$SECRET_PATH" ]; then
  log "Fetching secrets from Vault: $SECRET_PATH"
  export VAULT_ADDR VAULT_TOKEN

  SECRETS=$(vault kv get -format=json "$SECRET_PATH" 2>/dev/null | \
    python3 -c "
import json,sys
d=json.load(sys.stdin)['data']['data']
for k,v in d.items():
    print(f'{k}={v}')
" 2>/dev/null || echo "")

  while IFS='=' read -r key value; do
    [ -z "$key" ] && continue
    SECRET_FILE="$SECRETS_DIR/$key"
    echo -n "$value" > "$SECRET_FILE"
    chmod 400 "$SECRET_FILE"
    BUILD_ARGS+=("--secret" "id=$key,src=$SECRET_FILE")
    log "Secret mounted: $key (from Vault)"
  done <<< "$SECRETS"
fi

# Method 2: SSH agent forwarding for private repos
if [ -n "${SSH_AUTH_SOCK:-}" ]; then
  BUILD_ARGS+=("--ssh" "default=$SSH_AUTH_SOCK")
  log "SSH agent forwarded for private repo access"
fi

# Method 3: Harbor credentials (never in Dockerfile)
if [ -n "${HARBOR_PASSWORD:-}" ]; then
  HARBOR_CREDS_FILE="$SECRETS_DIR/harbor-creds"
  echo -n "$HARBOR_HOST:$HARBOR_USER:$HARBOR_PASSWORD" > "$HARBOR_CREDS_FILE"
  chmod 400 "$HARBOR_CREDS_FILE"
  BUILD_ARGS+=("--secret" "id=harbor-creds,src=$HARBOR_CREDS_FILE")
  log "Harbor credentials mounted as secret"
fi

# Build
log "Running docker build..."
echo ""
echo "# Example Dockerfile usage for BuildKit secrets:"
echo '# RUN --mount=type=secret,id=harbor-creds \
#     HARBOR_CREDS=$(cat /run/secrets/harbor-creds) \
#     docker login ... && pip install --index-url https://... .'
echo ""

docker build \
  --progress=plain \
  --no-cache=false \
  "${BUILD_ARGS[@]}" \
  -f "$DOCKERFILE" \
  -t "$IMAGE_TAG" \
  . 2>&1

# Verify secrets not captured in layers
log ""
log "Verifying no secrets in image layers..."
HISTORY=$(docker history --no-trunc "$IMAGE_TAG" 2>/dev/null | \
  grep -i "password\|secret\|token\|key" || echo "")

if [ -z "$HISTORY" ]; then
  echo -e "${GREEN}[PASS]${NC} No secrets found in image layer history"
else
  echo -e "${RED}[FAIL]${NC} Potential secrets in image layers:"
  echo "$HISTORY"
fi

echo ""
echo -e "${GREEN}[PASS]${NC} Build complete: $IMAGE_TAG"
log "Push to Harbor: docker push $HARBOR_HOST/app/$IMAGE_TAG"
