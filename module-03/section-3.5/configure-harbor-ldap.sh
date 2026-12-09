#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
LDAP_URL="${LDAP_URL:-ldaps://dc.corp.internal:636}"
LDAP_BASE_DN="${LDAP_BASE_DN:-dc=corp,dc=internal}"
LDAP_SEARCH_DN="${LDAP_SEARCH_DN:-cn=svc-harbor,ou=service-accounts,dc=corp,dc=internal}"
LDAP_SEARCH_PASSWORD="${LDAP_SEARCH_PASSWORD:-}"
LDAP_UID="${LDAP_UID:-sAMAccountName}"
LDAP_SCOPE="${LDAP_SCOPE:-2}"  # 2=subtree
LDAP_GROUP_BASE_DN="${LDAP_GROUP_BASE_DN:-ou=groups,dc=corp,dc=internal}"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }
[ -z "$LDAP_SEARCH_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set LDAP_SEARCH_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }
harbor_put() { curl -sk $AUTH -H "Content-Type: application/json" -X PUT "$API/$1" -d "$2"; }
harbor_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }

echo "=== Harbor LDAP Authentication Configuration ==="
echo "Harbor: $HARBOR_HOST | LDAP: $LDAP_URL"

# Get current auth mode
CURRENT_MODE=$(harbor_get "configurations" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('auth_mode', {}).get('value', 'db_auth'))
" 2>/dev/null || echo "db_auth")
echo "Current auth mode: $CURRENT_MODE"

# Set LDAP configuration
CONFIG_JSON=$(cat << EOF
{
  "auth_mode": "ldap_auth",
  "ldap_url": "$LDAP_URL",
  "ldap_base_dn": "$LDAP_BASE_DN",
  "ldap_search_dn": "$LDAP_SEARCH_DN",
  "ldap_search_password": "$LDAP_SEARCH_PASSWORD",
  "ldap_uid": "$LDAP_UID",
  "ldap_scope": $LDAP_SCOPE,
  "ldap_timeout": 5,
  "ldap_verify_cert": true,
  "ldap_group_base_dn": "$LDAP_GROUP_BASE_DN",
  "ldap_group_attribute_name": "memberOf",
  "ldap_group_search_scope": $LDAP_SCOPE
}
EOF
)

RESULT=$(harbor_put "configurations" "$CONFIG_JSON" 2>/dev/null || echo "error")
if [ -z "$RESULT" ] || [ "$RESULT" = "null" ]; then
  echo -e "$PASS LDAP configuration applied"
else
  echo -e "$FAIL LDAP configuration failed: $RESULT"
  exit 1
fi

# Test LDAP connection via API
echo ""
echo "--- Testing LDAP Connection ---"
LDAP_TEST=$(harbor_post "ldap/ping" '{}' 2>/dev/null || echo '{"success": false}')
SUCCESS=$(echo "$LDAP_TEST" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('success', False))
" 2>/dev/null || echo "False")

if [ "$SUCCESS" = "True" ] || [ "$SUCCESS" = "true" ]; then
  echo -e "$PASS LDAP connection test: success"
else
  echo -e "$FAIL LDAP connection test failed: $LDAP_TEST"
  echo -e "$WARN Check LDAP URL, credentials, and TLS certificate"
  exit 1
fi

echo ""
echo -e "$PASS Harbor LDAP authentication configured"
echo "  LDAP URL: $LDAP_URL"
echo "  Base DN:  $LDAP_BASE_DN"
echo "  Bind DN:  $LDAP_SEARCH_DN"
echo ""
echo "Run test-harbor-ldap-login.sh <username> to verify user authentication"
echo "Run sync-ldap-groups.sh to synchronize group membership"
