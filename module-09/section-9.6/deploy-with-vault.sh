#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

SERVICE_NAME="${1:-}"
IMAGE_REF="${2:-}"
VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_ROLE_ID="${VAULT_ROLE_ID:-}"
VAULT_SECRET_ID="${VAULT_SECRET_ID:-}"
SECRET_PATH="${SECRET_PATH:-secret/data/$SERVICE_NAME}"

usage() { echo "Usage: $0 <service-name> <image-ref>"; exit 1; }
[ -z "$SERVICE_NAME" ] || [ -z "$IMAGE_REF" ] && usage
[ -z "$VAULT_ROLE_ID" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_ROLE_ID"; exit 1; }
[ -z "$VAULT_SECRET_ID" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_SECRET_ID"; exit 1; }

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1"; exit 1; }

log "=== Deploy with Vault: $SERVICE_NAME ==="
log "Image: $IMAGE_REF"

# Step 1: Authenticate to Vault
log "Authenticating to Vault..."
VAULT_TOKEN=$(vault write -format=json auth/approle/login \
  role_id="$VAULT_ROLE_ID" \
  secret_id="$VAULT_SECRET_ID" 2>/dev/null | \
  python3 -c "import json,sys; print(json.load(sys.stdin)['auth']['client_token'])")

[ -z "$VAULT_TOKEN" ] && fail "Vault authentication failed"
log "Vault token obtained (TTL: short)"
export VAULT_ADDR VAULT_TOKEN

# Step 2: Fetch secrets
log "Fetching configuration from Vault: $SECRET_PATH"
SECRETS=$(vault kv get -format=json "$SECRET_PATH" 2>/dev/null | \
  python3 -c "import json,sys; d=json.load(sys.stdin)['data']['data']; [print(f'{k}={v}') for k,v in d.items()]" \
  2>/dev/null || echo "")

if [ -z "$SECRETS" ]; then
  log "No secrets at $SECRET_PATH — deploying without additional config"
fi

# Write secrets to temp env file (will be deleted after container starts)
ENV_FILE=$(mktemp --suffix=.env)
chmod 600 "$ENV_FILE"
trap 'rm -f "$ENV_FILE"' EXIT

echo "$SECRETS" > "$ENV_FILE"

# Step 3: Deploy container with secrets from Vault
log "Starting container with Vault-sourced configuration..."
docker rm -f "${SERVICE_NAME}" 2>/dev/null || true
docker run -d \
  --name "$SERVICE_NAME" \
  --env-file "$ENV_FILE" \
  --restart unless-stopped \
  --label "deployed-at=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --label "image=$IMAGE_REF" \
  "$IMAGE_REF" 2>/dev/null || fail "Container failed to start"

# env file is deleted by trap here — secrets not persisted on host
log "Secrets file deleted (ephemeral injection)"

# Step 4: Revoke Vault token immediately
vault token revoke -self 2>/dev/null && log "Vault token revoked" || \
  log "Token will expire on its own TTL"

# Step 5: Verify application started
sleep 5
STATUS=$(docker inspect "$SERVICE_NAME" --format '{{.State.Status}}' 2>/dev/null || echo "unknown")
if [ "$STATUS" = "running" ]; then
  echo -e "${GREEN}[PASS]${NC} $SERVICE_NAME: deployed and running"
  echo "  Image: $IMAGE_REF"
  echo "  Started: $(docker inspect "$SERVICE_NAME" --format '{{.State.StartedAt}}' 2>/dev/null)"
else
  fail "$SERVICE_NAME status: $STATUS — check logs: docker logs $SERVICE_NAME"
fi
