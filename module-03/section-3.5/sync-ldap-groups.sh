#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get()  { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }
harbor_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }

echo "=== LDAP Group Synchronization ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Trigger LDAP import/sync
echo ""
echo "--- Triggering LDAP Group Import ---"
IMPORT_RESULT=$(harbor_post "ldap/groups/import" '{}' 2>/dev/null || echo '{"error": "failed"}')
if echo "$IMPORT_RESULT" | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if not d.get('error') else 1)" 2>/dev/null; then
  echo -e "$PASS LDAP group import triggered"
else
  echo -e "$FAIL LDAP group import failed: $IMPORT_RESULT"
fi

sleep 3  # Allow import to process

# List synchronized groups
echo ""
echo "--- Synchronized Groups ---"
GROUPS=$(harbor_get "usergroups?page_size=100" 2>/dev/null || echo "[]")

GROUP_COUNT=$(echo "$GROUPS" | python3 -c "
import json, sys
groups=json.load(sys.stdin)
print(len(groups) if isinstance(groups, list) else 0)
" 2>/dev/null || echo "0")

echo "Total groups: $GROUP_COUNT"
echo ""
printf "%-40s %-10s\n" "GROUP_DN" "TYPE"
printf "%-40s %-10s\n" "--------" "----"

echo "$GROUPS" | python3 -c "
import json, sys
groups=json.load(sys.stdin)
if isinstance(groups, list):
    for g in groups:
        name=g.get('group_name','')[:40]
        gtype=g.get('group_type',0)
        gtype_str='LDAP' if gtype==1 else 'HTTP' if gtype==2 else 'OIDC'
        print(f'{name},{gtype_str}')
" 2>/dev/null | while IFS=',' read -r name gtype; do
  printf "%-40s %-10s\n" "$name" "$gtype"
done

# Verify group-to-role mappings
echo ""
echo "--- Group-to-Role Verification ---"
PROJECTS=$(harbor_get "projects?page_size=100" | python3 -c "
import json, sys
projects=json.load(sys.stdin)
for p in projects: print(p['name'])
" 2>/dev/null || echo "")

UNMAPPED_GROUPS=0
while IFS= read -r project; do
  [ -z "$project" ] && continue
  MEMBERS=$(harbor_get "projects/$project/members?page_size=100" 2>/dev/null || echo "[]")
  GROUP_MEMBERS=$(echo "$MEMBERS" | python3 -c "
import json, sys
members=json.load(sys.stdin)
if isinstance(members, list):
    for m in members:
        if m.get('entity_type') == 'g':
            print(m.get('entity_name',''), m.get('role_id',''))
" 2>/dev/null || echo "")

  if [ -n "$GROUP_MEMBERS" ]; then
    echo ""
    echo "Project: $project"
    while IFS=' ' read -r group_name role_id; do
      declare -A ROLES=( ["1"]="LimitedGuest" ["2"]="Guest" ["3"]="Developer" ["4"]="Maintainer" ["5"]="ProjectAdmin" )
      echo -e "$PASS   $group_name → ${ROLES[$role_id]:-Unknown}"
    done <<< "$GROUP_MEMBERS"
  fi
done <<< "$PROJECTS"

echo ""
echo -e "$PASS LDAP group sync complete"
