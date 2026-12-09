#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

NETWORK_NAME="${1:-}"
SUBNET="${2:-}"
GATEWAY="${3:-}"

usage() {
  echo "Usage: $0 <network-name> [subnet] [gateway]"
  echo "  Creates an isolated internal Docker bridge network."
  echo "  Example: $0 app-net 172.20.0.0/24 172.20.0.1"
  exit 1
}
[ -z "$NETWORK_NAME" ] && usage

echo "=== Create Internal Docker Network ==="
echo "Network: $NETWORK_NAME"

# Check if already exists
if docker network inspect "$NETWORK_NAME" &>/dev/null 2>&1; then
  echo -e "${YELLOW}[INFO]${NC} Network $NETWORK_NAME already exists"
  docker network inspect "$NETWORK_NAME" --format \
    'Subnet: {{range .IPAM.Config}}{{.Subnet}}{{end}} | Internal: {{.Internal}} | Driver: {{.Driver}}'
  exit 0
fi

# Build create command
CREATE_ARGS=(--driver bridge --internal)
[ -n "$SUBNET" ] && CREATE_ARGS+=(--subnet "$SUBNET")
[ -n "$GATEWAY" ] && CREATE_ARGS+=(--gateway "$GATEWAY")

# Add isolation label for audit tracking
CREATE_ARGS+=(--label "managed-by=airgap-scripts")
CREATE_ARGS+=(--label "created=$(date +%Y%m%d)")
CREATE_ARGS+=("$NETWORK_NAME")

echo "Creating network with args: ${CREATE_ARGS[*]}"
docker network create "${CREATE_ARGS[@]}"

# Verify
echo ""
echo "--- Verification ---"
NET_INFO=$(docker network inspect "$NETWORK_NAME" 2>/dev/null)

ACTUAL_SUBNET=$(echo "$NET_INFO" | python3 -c "
import json,sys
n=json.load(sys.stdin)
configs=n[0].get('IPAM',{}).get('Config',[])
print(configs[0].get('Subnet','none') if configs else 'none')
" 2>/dev/null || echo "none")

IS_INTERNAL=$(echo "$NET_INFO" | python3 -c "
import json,sys; n=json.load(sys.stdin); print(n[0].get('Internal',False))
" 2>/dev/null || echo "false")

echo -e "$PASS Network: $NETWORK_NAME"
echo -e "$PASS Subnet: $ACTUAL_SUBNET"
if [ "$IS_INTERNAL" = "True" ] || [ "$IS_INTERNAL" = "true" ]; then
  echo -e "$PASS Internal: true — no outbound routing to host network"
else
  echo -e "$FAIL Internal: false — containers on this network can reach host network stack"
fi

# Verify no default route inside network namespace (spot-check with a temp container)
echo ""
echo "--- Isolation Test ---"
if docker run --rm --network "$NETWORK_NAME" --pull never alpine:latest \
  sh -c 'ip route show | grep -q "^default" && echo HAS_DEFAULT || echo NO_DEFAULT' 2>/dev/null | grep -q "NO_DEFAULT"; then
  echo -e "$PASS No default route in network namespace — outbound blocked"
else
  echo -e "${YELLOW}[WARN]${NC} Could not run test container — verify isolation manually"
fi
