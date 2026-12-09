#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
DEST_HARBOR="${DEST_HARBOR:-harbor-dr.internal}"
DEST_PASSWORD="${DEST_PASSWORD:-}"
SOURCE_PROJECT="${SOURCE_PROJECT:-}"
DEST_PROJECT="${DEST_PROJECT:-}"

usage() {
  echo "Usage: SOURCE_PROJECT=infra DEST_PROJECT=infra DEST_HARBOR=harbor-dr.internal $0"
  exit 1
}

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }
[ -z "$SOURCE_PROJECT" ] && usage

DEST_PROJECT="${DEST_PROJECT:-$SOURCE_PROJECT}"
DEST_PASSWORD="${DEST_PASSWORD:-$HARBOR_PASSWORD}"

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }
harbor_get()  { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

log "=== Replication Policy Setup ==="
log "Source: $HARBOR_HOST/$SOURCE_PROJECT → Destination: $DEST_HARBOR/$DEST_PROJECT"

# Create registry endpoint
ENDPOINT_NAME="repl-target-${DEST_HARBOR%%.*}"
log "Creating registry endpoint: $ENDPOINT_NAME"

ENDPOINT_JSON=$(cat << EOF
{
  "name": "$ENDPOINT_NAME",
  "type": "harbor",
  "url": "https://$DEST_HARBOR",
  "credential": {
    "type": "basic",
    "access_key": "$HARBOR_USER",
    "access_secret": "$DEST_PASSWORD"
  },
  "insecure": false,
  "description": "Replication endpoint for $DEST_HARBOR"
}
EOF
)

ENDPOINT_RESULT=$(harbor_post "registries" "$ENDPOINT_JSON" 2>/dev/null || echo "{}")
ENDPOINT_ID=$(harbor_get "registries?name=$ENDPOINT_NAME" | python3 -c "
import json, sys
regs=json.load(sys.stdin)
print(regs[0]['id'] if regs else '')
" 2>/dev/null || echo "")

[ -z "$ENDPOINT_ID" ] && fail "Could not create or find endpoint $ENDPOINT_NAME"
log "Endpoint ID: $ENDPOINT_ID"

# Test endpoint connectivity
TEST_RESULT=$(harbor_post "registries/$ENDPOINT_ID/ping" '{}' 2>/dev/null || echo "error")
if [ "$TEST_RESULT" = "" ] || echo "$TEST_RESULT" | grep -q "healthy\|null"; then
  echo -e "${GREEN}[PASS]${NC} Endpoint connectivity: OK"
else
  echo -e "${YELLOW}[WARN]${NC} Endpoint test returned: $TEST_RESULT"
fi

# Create replication policy
POLICY_NAME="${SOURCE_PROJECT}-to-${DEST_HARBOR%%.*}"
log "Creating replication policy: $POLICY_NAME"

POLICY_JSON=$(cat << EOF
{
  "name": "$POLICY_NAME",
  "src_registry": null,
  "dest_registry": {"id": $ENDPOINT_ID},
  "dest_namespace": "$DEST_PROJECT",
  "filters": [
    {"type": "name", "value": "$SOURCE_PROJECT/**"},
    {"type": "tag", "value": "**", "decoration": "matches"}
  ],
  "trigger": {
    "type": "event_based",
    "trigger_settings": {}
  },
  "deletion": false,
  "override": true,
  "enabled": true,
  "description": "Replication: $HARBOR_HOST/$SOURCE_PROJECT → $DEST_HARBOR/$DEST_PROJECT"
}
EOF
)

POLICY_RESULT=$(harbor_post "replication/policies" "$POLICY_JSON" 2>/dev/null || echo "{}")
POLICY_ID=$(harbor_get "replication/policies?name=$POLICY_NAME" | python3 -c "
import json, sys
policies=json.load(sys.stdin)
print(policies[0]['id'] if policies else '')
" 2>/dev/null || echo "")

if [ -n "$POLICY_ID" ]; then
  echo -e "${GREEN}[PASS]${NC} Replication policy created (ID=$POLICY_ID)"

  # Trigger initial sync
  log "Triggering initial replication..."
  harbor_post "replication/executions" "{\"policy_id\": $POLICY_ID}" &>/dev/null || true
  log "Initial replication triggered — monitor with check-replication-status.sh"
else
  echo -e "${RED}[FAIL]${NC} Policy creation failed: $POLICY_RESULT"
  exit 1
fi
