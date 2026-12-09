#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
DB_HOST="${DB_HOST:-postgres.internal}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-harbor}"
DB_ADMIN_USER="${DB_ADMIN_USER:-postgres}"
DB_ADMIN_PASSWORD="${DB_ADMIN_PASSWORD:-}"
LEASE_TTL="${LEASE_TTL:-1h}"
MAX_LEASE_TTL="${MAX_LEASE_TTL:-24h}"

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
[ -z "$DB_ADMIN_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set DB_ADMIN_PASSWORD"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Vault Database Engine Setup (PostgreSQL) ==="
echo "DB: $DB_HOST:$DB_PORT/$DB_NAME"

# Enable database secrets engine
vault secrets enable -path=database database 2>/dev/null || echo "database/ already enabled"

# Configure PostgreSQL connection
vault write database/config/$DB_NAME \
  plugin_name="postgresql-database-plugin" \
  allowed_roles="*" \
  connection_url="postgresql://{{username}}:{{password}}@$DB_HOST:$DB_PORT/$DB_NAME" \
  username="$DB_ADMIN_USER" \
  password="$DB_ADMIN_PASSWORD" 2>/dev/null

echo -e "${GREEN}[PASS]${NC} Database connection configured: $DB_NAME"

# Rotate the static admin password (Vault manages it now)
vault write -force "database/rotate-root/$DB_NAME" 2>/dev/null && \
  echo -e "${GREEN}[PASS]${NC} Admin password rotated — Vault now manages it" || \
  echo -e "${YELLOW}[WARN]${NC} Password rotation skipped"

# Create roles for different access levels
# Read-only role
vault write "database/roles/${DB_NAME}-readonly" \
  db_name="$DB_NAME" \
  creation_statements="CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}'; GRANT CONNECT ON DATABASE $DB_NAME TO \"{{name}}\"; GRANT SELECT ON ALL TABLES IN SCHEMA public TO \"{{name}}\";" \
  default_ttl="$LEASE_TTL" \
  max_ttl="$MAX_LEASE_TTL" 2>/dev/null

# Read-write role
vault write "database/roles/${DB_NAME}-readwrite" \
  db_name="$DB_NAME" \
  creation_statements="CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}'; GRANT CONNECT ON DATABASE $DB_NAME TO \"{{name}}\"; GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO \"{{name}}\";" \
  default_ttl="$LEASE_TTL" \
  max_ttl="$MAX_LEASE_TTL" 2>/dev/null

echo -e "${GREEN}[PASS]${NC} Roles created: ${DB_NAME}-readonly, ${DB_NAME}-readwrite"

# Test credential issuance
echo ""
echo "--- Verifying credential issuance ---"
TEST_CRED=$(vault read -format=json "database/creds/${DB_NAME}-readonly" 2>/dev/null || echo "{}")
TEST_USER=$(echo "$TEST_CRED" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('username',''))" 2>/dev/null || echo "")
LEASE_ID=$(echo "$TEST_CRED" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('lease_id',''))" 2>/dev/null || echo "")

if [ -n "$TEST_USER" ]; then
  echo -e "${GREEN}[PASS]${NC} Test credential issued: $TEST_USER"
  # Revoke test credential immediately
  [ -n "$LEASE_ID" ] && vault lease revoke "$LEASE_ID" &>/dev/null 2>&1 && \
    echo -e "${GREEN}[PASS]${NC} Test credential revoked"
else
  echo -e "${YELLOW}[WARN]${NC} Could not issue test credential — verify DB connectivity"
fi

echo ""
echo "Issue credential: vault read database/creds/${DB_NAME}-readonly"
