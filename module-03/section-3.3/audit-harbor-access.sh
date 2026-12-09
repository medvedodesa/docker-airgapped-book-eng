#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
REPORT="harbor-access-audit-$(date +%Y%m%d).csv"
FINDINGS=0

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

echo "=== Harbor Access Rights Audit ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Write CSV header
echo "project,username,role,is_admin,account_type,finding" > "$REPORT"

# Get all projects
PROJECTS=$(harbor_get "projects?page_size=100" | python3 -c "
import json, sys
projects=json.load(sys.stdin)
for p in projects: print(p['name'])
" 2>/dev/null || echo "")

# Role mapping
declare -A ROLE_NAMES=( ["1"]="LimitedGuest" ["2"]="Guest" ["3"]="Developer" ["4"]="Maintainer" ["5"]="ProjectAdmin" )

printf "%-25s %-25s %-15s %-10s\n" "PROJECT" "USER" "ROLE" "FINDING"
printf "%-25s %-25s %-15s %-10s\n" "-------" "----" "----" "-------"

while IFS= read -r project; do
  [ -z "$project" ] && continue

  MEMBERS=$(harbor_get "projects/$project/members?page_size=100" 2>/dev/null || echo "[]")
  echo "$MEMBERS" | python3 -c "
import json, sys
members=json.load(sys.stdin)
for m in members:
    if isinstance(m, dict):
        name=m.get('entity_name','')
        role=m.get('role_id',0)
        etype=m.get('entity_type','u')
        print(f'{name},{role},{etype}')
" 2>/dev/null | while IFS=',' read -r username role_id entity_type; do
    [ -z "$username" ] && continue
    ROLE_NAME="${ROLE_NAMES[$role_id]:-Unknown($role_id)}"
    FINDING=""

    # Flag: Docker hosts (service accounts) with Developer or higher
    if echo "$username" | grep -qiE "docker|node|worker|runner"; then
      if [ "$role_id" -ge 3 ] 2>/dev/null; then
        FINDING="EXCESSIVE_PRIVILEGE"
        echo -e "$FAIL Docker host account '$username' has role $ROLE_NAME in $project (max: Guest)"
        ((FINDINGS++)) 2>/dev/null || true
      fi
    fi

    # Flag: ProjectAdmin outside of infra/ops team
    if [ "$role_id" -eq 5 ] 2>/dev/null; then
      FINDING="ADMIN_ROLE_REVIEW"
      echo -e "$WARN User '$username' has ProjectAdmin in $project — verify authorization"
    fi

    # Flag: robot accounts with overly broad scope
    if [ "$entity_type" = "r" ] && [ "$role_id" -ge 4 ] 2>/dev/null; then
      FINDING="ROBOT_HIGH_PRIVILEGE"
      echo -e "$WARN Robot account '$username' has $ROLE_NAME — review if Developer access is needed"
    fi

    printf "%-25s %-25s %-15s %-10s\n" "$project" "$username" "$ROLE_NAME" "${FINDING:-OK}"
    echo "$project,$username,$ROLE_NAME,false,$entity_type,${FINDING:-OK}" >> "$REPORT"
  done
done <<< "$PROJECTS"

# Check system admin users
echo ""
echo "--- System Admin Users ---"
USERS=$(harbor_get "users?page_size=100" 2>/dev/null | python3 -c "
import json, sys
users=json.load(sys.stdin)
for u in users:
    if u.get('sysadmin_flag', False):
        print(u.get('username',''))
" 2>/dev/null || echo "")

if [ -n "$USERS" ]; then
  while IFS= read -r user; do
    echo -e "$WARN System admin: $user — verify authorization for Harbor sysadmin role"
  done <<< "$USERS"
fi

echo ""
echo "=== Summary ==="
echo "Report saved: $REPORT"
echo "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
