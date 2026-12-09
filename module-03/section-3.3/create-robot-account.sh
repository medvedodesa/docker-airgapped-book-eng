#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
ROBOT_NAME="${1:-}"
ROBOT_PROJECT="${2:-}"
VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
EXPIRY_DAYS="${EXPIRY_DAYS:-90}"

usage() {
  echo "Usage: $0 <robot-name> <project>"
  echo "  Creates a Harbor Robot Account scoped to the specified project."
  echo "  Token is stored in Vault at secret/harbor/robot-accounts/<name>"
  exit 1
}

[ -z "$ROBOT_NAME" ] || [ -z "$ROBOT_PROJECT" ] && usage
[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

# Calculate expiry epoch
EXPIRY_EPOCH=$(date -d "+${EXPIRY_DAYS} days" +%s 2>/dev/null || \
               date -v "+${EXPIRY_DAYS}d" +%s 2>/dev/null || \
               echo $(( $(date +%s) + EXPIRY_DAYS * 86400 )))

# Get project ID
PROJECT_ID=$(curl -sk $AUTH -H "Content-Type: application/json" \
  "$API/projects?name=$ROBOT_PROJECT" | python3 -c "
import json, sys
projects=json.load(sys.stdin)
print(projects[0]['id'] if projects else '')
" 2>/dev/null || echo "")
[ -z "$PROJECT_ID" ] && fail "Project not found: $ROBOT_PROJECT"

log "Creating robot account: $ROBOT_NAME in project $ROBOT_PROJECT (ID=$PROJECT_ID)"
log "Expiry: +${EXPIRY_DAYS} days ($(date -d "+${EXPIRY_DAYS} days" +%Y-%m-%d 2>/dev/null || echo 'unknown'))"

ROBOT_JSON=$(cat << EOF
{
  "name": "$ROBOT_NAME",
  "description": "CI/CD robot for $ROBOT_PROJECT — expires in ${EXPIRY_DAYS}d",
  "duration": $EXPIRY_DAYS,
  "disable": false,
  "level": "project",
  "permissions": [
    {
      "kind": "project",
      "namespace": "$ROBOT_PROJECT",
      "access": [
        {"resource": "repository", "action": "push"},
        {"resource": "repository", "action": "pull"},
        {"resource": "artifact", "action": "read"},
        {"resource": "tag", "action": "create"}
      ]
    }
  ]
}
EOF
)

RESPONSE=$(curl -sk $AUTH -H "Content-Type: application/json" \
  -X POST "$API/robots" \
  -d "$ROBOT_JSON" 2>/dev/null || echo "{}")

ROBOT_TOKEN=$(echo "$RESPONSE" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('secret', ''))
" 2>/dev/null || echo "")

ROBOT_ID=$(echo "$RESPONSE" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('id', ''))
" 2>/dev/null || echo "")

[ -z "$ROBOT_TOKEN" ] && fail "Robot account creation failed: $RESPONSE"

echo -e "${GREEN}[PASS]${NC} Robot account created: robot\$$ROBOT_NAME (ID=$ROBOT_ID)"

# Store token in Vault
if [ -n "$VAULT_TOKEN" ] && command -v vault &>/dev/null; then
  log "Storing token in Vault..."
  VAULT_PATH="secret/harbor/robot-accounts/$ROBOT_NAME"
  vault kv put "$VAULT_PATH" \
    username="robot\$$ROBOT_PROJECT+$ROBOT_NAME" \
    password="$ROBOT_TOKEN" \
    harbor_host="$HARBOR_HOST" \
    project="$ROBOT_PROJECT" \
    expires_at="$(date -d "+${EXPIRY_DAYS} days" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo 'unknown')" \
    2>/dev/null
  echo -e "${GREEN}[PASS]${NC} Token stored in Vault at: $VAULT_PATH"
  echo "         DO NOT store the token below in GitLab CI variables in plaintext"
else
  echo -e "${YELLOW}[WARN]${NC} Vault not available — store token securely:"
  echo "  Username: robot\$$ROBOT_PROJECT+$ROBOT_NAME"
  echo "  Password: $ROBOT_TOKEN"
  echo "  Store in Vault or encrypted secrets manager, NOT in plaintext"
fi
