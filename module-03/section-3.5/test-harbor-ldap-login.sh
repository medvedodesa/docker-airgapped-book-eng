#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
USERNAME="${1:-}"
REPORT="ldap-integration-test-$(date +%Y%m%d).txt"

usage() {
  echo "Usage: $0 <username>"
  echo "  Tests LDAP authentication for the specified user."
  echo "  Password is prompted interactively."
  exit 1
}

[ -z "$USERNAME" ] && usage

echo "=== Harbor LDAP Login Test ==="
echo "Harbor: $HARBOR_HOST"
echo "User:   $USERNAME"
echo "Date:   $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Prompt for password (not storing in env/history)
read -rsp "Enter password for $USERNAME: " USER_PASSWORD
echo ""

{
  echo "LDAP Login Test"
  echo "Harbor: $HARBOR_HOST"
  echo "User: $USERNAME"
  echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo ""
} > "$REPORT"

# Test 1: Harbor API login
echo ""
echo "--- Test 1: Harbor API Authentication ---"
HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" \
  -u "$USERNAME:$USER_PASSWORD" \
  "https://$HARBOR_HOST/api/v2.0/users/current" 2>/dev/null || echo "000")

if [ "$HTTP_CODE" = "200" ]; then
  echo -e "$PASS API authentication: HTTP $HTTP_CODE"
  echo "API authentication: PASS (HTTP $HTTP_CODE)" >> "$REPORT"

  # Get user details
  USER_INFO=$(curl -sk -u "$USERNAME:$USER_PASSWORD" \
    "https://$HARBOR_HOST/api/v2.0/users/current" 2>/dev/null || echo "{}")
  DISPLAY_NAME=$(echo "$USER_INFO" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print(d.get('realname', d.get('username', 'unknown')))
" 2>/dev/null || echo "unknown")
  ADMIN=$(echo "$USER_INFO" | python3 -c "
import json, sys
d=json.load(sys.stdin)
print('yes' if d.get('sysadmin_flag', False) else 'no')
" 2>/dev/null || echo "unknown")
  echo "  Display name: $DISPLAY_NAME"
  echo "  System admin: $ADMIN"
  echo "  Display name: $DISPLAY_NAME | System admin: $ADMIN" >> "$REPORT"
else
  echo -e "$FAIL API authentication failed: HTTP $HTTP_CODE"
  echo "API authentication: FAIL (HTTP $HTTP_CODE)" >> "$REPORT"
  case "$HTTP_CODE" in
    "401") echo "  Cause: Invalid credentials or user not in LDAP" ;;
    "000") echo "  Cause: Harbor unreachable" ;;
    *)     echo "  Cause: Unexpected HTTP response" ;;
  esac
fi

# Test 2: Docker login
echo ""
echo "--- Test 2: Docker Login ---"
DOCKER_LOGIN=$(echo "$USER_PASSWORD" | docker login "$HARBOR_HOST" \
  -u "$USERNAME" --password-stdin 2>&1 || echo "failed")
if echo "$DOCKER_LOGIN" | grep -q "Login Succeeded"; then
  echo -e "$PASS docker login: success"
  echo "Docker login: PASS" >> "$REPORT"
  docker logout "$HARBOR_HOST" &>/dev/null 2>&1 || true
else
  echo -e "$FAIL docker login failed"
  echo "Docker login: FAIL" >> "$REPORT"
fi

# Clear password from memory
USER_PASSWORD=""

echo ""
echo "C-3.5-1 artifact: $REPORT"
[ "$HTTP_CODE" = "200" ] && exit 0 || exit 1
