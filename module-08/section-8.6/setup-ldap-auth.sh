#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
LDAP_URL="${LDAP_URL:-ldaps://dc.corp.internal:636}"
LDAP_BASE_DN="${LDAP_BASE_DN:-dc=corp,dc=internal}"
LDAP_BIND_DN="${LDAP_BIND_DN:-cn=svc-vault,ou=service-accounts,dc=corp,dc=internal}"
LDAP_BIND_PASSWORD="${LDAP_BIND_PASSWORD:-}"
LDAP_USER_ATTR="${LDAP_USER_ATTR:-sAMAccountName}"
LDAP_GROUP_FILTER="${LDAP_GROUP_FILTER:-(|(memberUid={{.Username}})(member={{.UserDN}})(uniqueMember={{.UserDN}}))}"
LDAP_GROUP_DN="${LDAP_GROUP_DN:-ou=groups,dc=corp,dc=internal}"

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
[ -z "$LDAP_BIND_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set LDAP_BIND_PASSWORD"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Vault LDAP Authentication Setup ==="
echo "LDAP: $LDAP_URL"

# Enable LDAP auth
vault auth enable ldap 2>/dev/null || echo "ldap auth already enabled"

# Configure LDAP connection
vault write auth/ldap/config \
  url="$LDAP_URL" \
  binddn="$LDAP_BIND_DN" \
  bindpass="$LDAP_BIND_PASSWORD" \
  userdn="$LDAP_BASE_DN" \
  userattr="$LDAP_USER_ATTR" \
  groupdn="$LDAP_GROUP_DN" \
  groupfilter="$LDAP_GROUP_FILTER" \
  groupattr="cn" \
  tls_min_version="tls12" \
  insecure_tls=false 2>/dev/null

echo -e "${GREEN}[PASS]${NC} LDAP configuration applied"

# Create group-to-policy mappings
declare -A GROUP_POLICIES=(
  ["infra-admins"]="infra-admin"
  ["vault-operators"]="vault-operator"
  ["harbor-team"]="harbor-ops"
  ["gitlab-ci"]="gitlab-ci"
  ["readonly"]="read-only"
)

echo ""
echo "--- Group Policy Mappings ---"
for group in "${!GROUP_POLICIES[@]}"; do
  policy="${GROUP_POLICIES[$group]}"
  vault write "auth/ldap/groups/$group" policies="$policy" 2>/dev/null
  echo -e "${GREEN}[PASS]${NC} $group → policy: $policy"
done

# Test connection
echo ""
echo "--- Connection Test ---"
ACCESSOR=$(vault auth list -format=json 2>/dev/null | python3 -c "
import json,sys
auths=json.load(sys.stdin)
for path, info in auths.items():
    if info.get('type') == 'ldap':
        print(path)
        break
" 2>/dev/null || echo "")

if [ -n "$ACCESSOR" ]; then
  echo -e "${GREEN}[PASS]${NC} LDAP auth mounted at: $ACCESSOR"
fi

echo ""
echo "Test login: vault login -method=ldap username=<your-username>"
echo ""
echo -e "${YELLOW}[NOTE]${NC} Users can now authenticate with: LDAP username + LDAP password"
