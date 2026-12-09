#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
ROLE_NAME="${ROLE_NAME:-gitlab-ci}"
PROJECT_PATH="${PROJECT_PATH:-}"  # e.g., "mygroup/myapp"
TOKEN_TTL="${TOKEN_TTL:-15m}"
SECRET_ID_TTL="${SECRET_ID_TTL:-1h}"
SECRET_ID_NUM_USES="${SECRET_ID_NUM_USES:-5}"

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Vault AppRole for CI/CD ==="
echo "Role: $ROLE_NAME | Token TTL: $TOKEN_TTL"

# Enable AppRole
vault auth enable approle 2>/dev/null || true

# Create minimal policy for CI/CD
POLICY_NAME="${ROLE_NAME}-policy"
vault policy write "$POLICY_NAME" - << EOF
# CI/CD Pipeline policy — minimal permissions
# Read application secrets
path "secret/data/app/*" {
  capabilities = ["read"]
}

# Read database credentials
path "database/creds/app-readwrite" {
  capabilities = ["read"]
}

# Issue TLS certificates
path "pki_int/issue/internal-server" {
  capabilities = ["update"]
}

# Sign images via Cosign/Transit
path "transit/sign/cosign-signing-key" {
  capabilities = ["update"]
}
EOF

# Create AppRole with tight constraints
vault write "auth/approle/role/$ROLE_NAME" \
  policies="$POLICY_NAME" \
  token_ttl="$TOKEN_TTL" \
  token_max_ttl="$TOKEN_TTL" \
  secret_id_ttl="$SECRET_ID_TTL" \
  secret_id_num_uses="$SECRET_ID_NUM_USES" \
  bind_secret_id=true \
  token_no_default_policy=true 2>/dev/null

ROLE_ID=$(vault read -field=role_id "auth/approle/role/$ROLE_NAME/role-id")
echo -e "${GREEN}[PASS]${NC} AppRole created: $ROLE_NAME"
echo "  Role ID: $ROLE_ID"
echo "  Token TTL: $TOKEN_TTL (short — expires quickly)"
echo "  Secret ID: $SECRET_ID_NUM_USES uses, $SECRET_ID_TTL lifetime"

# Generate initial Secret ID for CI/CD variable
SECRET_ID=$(vault write -format=json -f "auth/approle/role/$ROLE_NAME/secret-id" | \
  python3 -c "import json,sys; print(json.load(sys.stdin)['data']['secret_id'])")

echo ""
echo -e "${YELLOW}[GITLAB CI VARIABLES]${NC}"
echo "  VAULT_ROLE_ID:    $ROLE_ID"
echo "  VAULT_SECRET_ID:  $SECRET_ID  ← masked, protected variable"
echo "  VAULT_ADDR:       $VAULT_ADDR"
echo ""
echo -e "${YELLOW}[CI USAGE]${NC}"
cat << 'PIPELINE'
  # In .gitlab-ci.yml:
  secrets:
    VAULT_TOKEN:
      vault: role-id/secret-id  # or use vault CLI in script

  # Or in script:
  - export VAULT_TOKEN=$(vault write -format=json auth/approle/login \
      role_id="$VAULT_ROLE_ID" secret_id="$VAULT_SECRET_ID" | \
      python3 -c "import json,sys; print(json.load(sys.stdin)['auth']['client_token'])")
  - vault kv get -field=password secret/app/myapp
PIPELINE
