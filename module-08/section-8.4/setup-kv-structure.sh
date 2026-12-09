#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo -e "${GREEN}[INFO]${NC} ==> Vault KV v2 Structure Setup"

# Enable KV v2 engine
vault secrets enable -path=secret kv-v2 2>/dev/null || echo "secret/ already enabled"

# Create base path structure with placeholder secrets
KV_PATHS=(
  "secret/harbor/admin"
  "secret/harbor/robot-accounts/placeholder"
  "secret/gitlab/root"
  "secret/gitlab/runners"
  "secret/vault/unseal-info"
  "secret/pki/intermediate-ca"
  "secret/database/harbor-db"
  "secret/database/gitlab-db"
  "secret/spire/join-tokens"
  "secret/certificates/wildcard-internal"
)

for path in "${KV_PATHS[@]}"; do
  vault kv put "$path" \
    placeholder="true" \
    created_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    created_by="setup-kv-structure.sh" 2>/dev/null && \
    echo -e "${GREEN}[PASS]${NC} Created: $path" || \
    echo -e "${YELLOW}[SKIP]${NC} Already exists: $path"
done

# Create policies for each team
echo ""
echo -e "${GREEN}[INFO]${NC} Creating access policies..."

# Harbor operators — read harbor secrets only
vault policy write harbor-ops - << 'EOF'
path "secret/data/harbor/*" {
  capabilities = ["read", "list"]
}
path "secret/metadata/harbor/*" {
  capabilities = ["list"]
}
EOF

# GitLab CI — read gitlab and app secrets
vault policy write gitlab-ci - << 'EOF'
path "secret/data/gitlab/runners" {
  capabilities = ["read"]
}
path "secret/data/database/*" {
  capabilities = ["read"]
}
path "pki_int/issue/internal-server" {
  capabilities = ["update"]
}
EOF

# Infra admins — full access except vault internal
vault policy write infra-admin - << 'EOF'
path "secret/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
path "pki_int/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
path "database/*" {
  capabilities = ["create", "read", "update", "delete", "list"]
}
EOF

echo ""
echo -e "${GREEN}[PASS]${NC} KV v2 structure initialized"
echo "Paths: ${#KV_PATHS[@]} | Policies: harbor-ops, gitlab-ci, infra-admin"
echo ""
echo "List structure: vault kv list secret/"
