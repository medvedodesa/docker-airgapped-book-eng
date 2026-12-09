#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

WORKLOAD_NAME="${1:-}"
DOCKER_IMAGE="${2:-}"
SPIFFE_ID="${3:-}"
SPIRE_SERVER_SOCK="${SPIRE_SERVER_SOCK:-/tmp/spire-server/private/api.sock}"
TRUST_DOMAIN="${TRUST_DOMAIN:-airgap.local}"

usage() {
  echo "Usage: $0 <workload-name> <docker-image> [spiffe-id]"
  echo "  workload-name:  short name (e.g., payment-service)"
  echo "  docker-image:   exact Docker image name (e.g., harbor.internal/app/payment:v1.2)"
  echo "  spiffe-id:      override SPIFFE ID (default: spiffe://<trust_domain>/workload/<name>)"
  exit 1
}

[ -z "$WORKLOAD_NAME" ] || [ -z "$DOCKER_IMAGE" ] && usage
[ -z "$SPIFFE_ID" ] && SPIFFE_ID="spiffe://$TRUST_DOMAIN/workload/$WORKLOAD_NAME"

command -v spire-server &>/dev/null || { echo -e "${RED}[ERROR]${NC} spire-server CLI not found"; exit 1; }

echo "=== SPIRE Workload Registration ==="
echo "Workload:  $WORKLOAD_NAME"
echo "Image:     $DOCKER_IMAGE"
echo "SPIFFE ID: $SPIFFE_ID"
echo ""

# Check SPIRE Server health
if ! spire-server healthcheck -socketPath "$SPIRE_SERVER_SOCK" &>/dev/null 2>&1; then
  echo -e "$FAIL SPIRE Server not healthy at $SPIRE_SERVER_SOCK"
  exit 1
fi

# Create registration entry with Docker selectors
echo "Creating registration entry..."
ENTRY_ID=$(spire-server entry create \
  -socketPath "$SPIRE_SERVER_SOCK" \
  -spiffeID "$SPIFFE_ID" \
  -parentID "spiffe://$TRUST_DOMAIN/agent/$(hostname)" \
  -selector "docker:image:$DOCKER_IMAGE" \
  -selector "docker:label:app:$WORKLOAD_NAME" \
  -ttl 3600 \
  -admin 2>/dev/null | grep "Entry ID" | awk '{print $NF}' || echo "")

if [ -n "$ENTRY_ID" ]; then
  echo -e "$PASS Entry created: ID=$ENTRY_ID"
  echo "  SPIFFE ID: $SPIFFE_ID"
  echo "  Selectors: docker:image:$DOCKER_IMAGE"
else
  # Entry may already exist — check
  EXISTING=$(spire-server entry show \
    -socketPath "$SPIRE_SERVER_SOCK" \
    -spiffeID "$SPIFFE_ID" 2>/dev/null || echo "")
  if [ -n "$EXISTING" ]; then
    echo -e "${YELLOW}[INFO]${NC} Entry already exists for $SPIFFE_ID"
  else
    echo -e "$FAIL Failed to create entry — check SPIRE Server logs"
    exit 1
  fi
fi

# Verify SVID can be issued for this workload
echo ""
echo "--- SVID Issuance Check ---"
SPIRE_AGENT_SOCK="${SPIRE_AGENT_SOCK:-/tmp/spire-agent/public/api.sock}"
if [ -S "$SPIRE_AGENT_SOCK" ]; then
  SVID_OUTPUT=$(spire-agent api fetch svid \
    -socketPath "$SPIRE_AGENT_SOCK" 2>/dev/null || echo "")

  if echo "$SVID_OUTPUT" | grep -q "$SPIFFE_ID"; then
    echo -e "$PASS SVID issued for $SPIFFE_ID"
    EXPIRY=$(echo "$SVID_OUTPUT" | grep -A5 "$SPIFFE_ID" | grep "Expiry\|expires" | head -1 || echo "")
    [ -n "$EXPIRY" ] && echo "  $EXPIRY"
  else
    echo -e "${YELLOW}[WARN]${NC} SVID not yet visible — agent may need to sync (wait 30s and retry)"
    echo "  Run: spire-agent api fetch svid -socketPath $SPIRE_AGENT_SOCK"
  fi
else
  echo -e "${YELLOW}[WARN]${NC} SPIRE Agent socket not available — cannot verify SVID issuance"
fi

echo ""
echo -e "$PASS Workload $WORKLOAD_NAME registered in SPIRE"
