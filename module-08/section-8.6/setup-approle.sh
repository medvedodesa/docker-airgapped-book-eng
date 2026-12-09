#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
ROLE_NAME="${1:-}"
POLICY_NAME="${2:-}"
SECRET_ID_TTL="${SECRET_ID_TTL:-24h}"
SECRET_ID_NUM_USES="${SECRET_ID_NUM_USES:-10}"
TOKEN_TTL="${TOKEN_TTL:-1h}"
TOKEN_MAX_TTL="${TOKEN_MAX_TTL:-4h}"
BOUND_CIDR="${BOUND_CIDR:-}"  # optional: restrict to IP range

usage() { echo "Usage: $0 <role-name> <policy-name>"; exit 1; }
[ -z "$ROLE_NAME" ] || [ -z "$POLICY_NAME" ] && usage
[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== AppRole Setup ==="
echo "Role: $ROLE_NAME | Policy: $POLICY_NAME"

# Enable AppRole auth
vault auth enable approle 2>/dev/null || echo "approle already enabled"

# Build role create args
ROLE_ARGS=(
  "auth/approle/role/$ROLE_NAME"
  "policies=$POLICY_NAME"
  "token_ttl=$TOKEN_TTL"
  "token_max_ttl=$TOKEN_MAX_TTL"
  "secret_id_ttl=$SECRET_ID_TTL"
  "secret_id_num_uses=$SECRET_ID_NUM_USES"
)

# Add CIDR restriction if provided
[ -n "$BOUND_CIDR" ] && ROLE_ARGS+=(
  "secret_id_bound_cidrs=$BOUND_CIDR"
  "token_bound_cidrs=$BOUND_CIDR"
)

vault write "${ROLE_ARGS[@]}" 2>/dev/null

ROLE_ID=$(vault read -field=role_id "auth/approle/role/$ROLE_NAME/role-id" 2>/dev/null || echo "")

echo -e "${GREEN}[PASS]${NC} AppRole created: $ROLE_NAME"
echo "  Role ID:        $ROLE_ID"
echo "  Secret ID TTL:  $SECRET_ID_TTL"
echo "  Secret ID uses: $SECRET_ID_NUM_USES"
echo "  Token TTL:      $TOKEN_TTL/$TOKEN_MAX_TTL"
[ -n "$BOUND_CIDR" ] && echo "  CIDR:           $BOUND_CIDR"
echo ""
echo "Generate Secret ID: generate-secret-id.sh $ROLE_NAME"
echo "Role ID stored:  vault read auth/approle/role/$ROLE_NAME/role-id"
