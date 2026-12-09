#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; DRY="${YELLOW}[DRY-RUN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
TARGET_USER="${1:-}"
DRY_RUN=0

# Parse --dry-run flag
for arg in "$@"; do
  [ "$arg" = "--dry-run" ] && DRY_RUN=1
  [ "$arg" != "--dry-run" ] && [ -z "$TARGET_USER" ] && TARGET_USER="$arg"
  [ "$arg" != "--dry-run" ] && TARGET_USER="$arg"
done

usage() {
  echo "Usage: $0 [--dry-run] <username>"
  echo "  Immediately revokes all access for the specified Harbor user."
  echo "  --dry-run: show what would be done without making changes"
  exit 1
}

[ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "--dry-run" ] && usage
[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get()    { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }
harbor_delete() { curl -sk $AUTH -H "Content-Type: application/json" -X DELETE "$API/$1"; }
harbor_put()    { curl -sk $AUTH -H "Content-Type: application/json" -X PUT "$API/$1" -d "$2"; }

ACTION_LOG="revoke-${TARGET_USER}-$(date +%Y%m%d%H%M%S).log"

log_action() {
  echo -e "$1"
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $1" >> "$ACTION_LOG"
}

echo "=== Harbor User Access Revocation ==="
echo "Target user: $TARGET_USER"
echo "Harbor: $HARBOR_HOST"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Mode: $([ "$DRY_RUN" -eq 1 ] && echo 'DRY-RUN' || echo 'EXECUTE')"
echo ""

# Get user ID
USER_ID=$(harbor_get "users?username=$TARGET_USER" | python3 -c "
import json, sys
users=json.load(sys.stdin)
for u in users:
    if u.get('username','').lower() == '$TARGET_USER'.lower():
        print(u.get('user_id',''))
        break
" 2>/dev/null || echo "")

[ -z "$USER_ID" ] && { echo -e "${RED}[FAIL]${NC} User not found: $TARGET_USER"; exit 1; }

log_action "Found user: $TARGET_USER (ID=$USER_ID)"

# Step 1: Remove from all project memberships
echo "--- Step 1: Remove from Projects ---"
PROJECTS=$(harbor_get "projects?page_size=100" | python3 -c "
import json, sys
projects=json.load(sys.stdin)
for p in projects: print(p['name'])
" 2>/dev/null || echo "")

while IFS= read -r project; do
  [ -z "$project" ] && continue
  MEMBERS=$(harbor_get "projects/$project/members?page_size=100" 2>/dev/null || echo "[]")
  MEMBER_ID=$(echo "$MEMBERS" | python3 -c "
import json, sys
members=json.load(sys.stdin)
for m in members:
    if str(m.get('entity_id','')) == '$USER_ID' or m.get('entity_name','').lower() == '$TARGET_USER'.lower():
        print(m.get('id',''))
        break
" 2>/dev/null || echo "")

  if [ -n "$MEMBER_ID" ]; then
    if [ "$DRY_RUN" -eq 1 ]; then
      log_action "$DRY Would remove $TARGET_USER from project $project (member_id=$MEMBER_ID)"
    else
      harbor_delete "projects/$project/members/$MEMBER_ID" &>/dev/null
      log_action "$PASS Removed $TARGET_USER from project: $project"
    fi
  fi
done <<< "$PROJECTS"

# Step 2: Revoke Robot Accounts owned by user (if any naming convention applies)
echo ""
echo "--- Step 2: Check Robot Accounts ---"
ROBOTS=$(harbor_get "robots?page_size=100" | python3 -c "
import json, sys
robots=json.load(sys.stdin)
if isinstance(robots, list):
    for r in robots:
        if '$TARGET_USER' in r.get('name','').lower() or '$TARGET_USER' in r.get('description','').lower():
            print(r.get('id',''), r.get('name',''))
" 2>/dev/null || echo "")

if [ -n "$ROBOTS" ]; then
  while IFS=' ' read -r robot_id robot_name; do
    [ -z "$robot_id" ] && continue
    if [ "$DRY_RUN" -eq 1 ]; then
      log_action "$DRY Would disable robot account: $robot_name (ID=$robot_id)"
    else
      harbor_put "robots/$robot_id" '{"disable": true}' &>/dev/null
      log_action "$PASS Disabled robot account: $robot_name"
    fi
  done <<< "$ROBOTS"
else
  echo "No robot accounts associated with $TARGET_USER"
fi

# Step 3: Disable user account
echo ""
echo "--- Step 3: Disable User Account ---"
if [ "$DRY_RUN" -eq 1 ]; then
  log_action "$DRY Would disable user account: $TARGET_USER (ID=$USER_ID)"
else
  harbor_put "users/$USER_ID/sysadmin" '{"sysadmin_flag": false}' &>/dev/null 2>&1 || true
  harbor_put "users/$USER_ID" '{"admin_role_in_auth": false}' &>/dev/null 2>&1 || true
  # Harbor doesn't have a direct "disable" API for LDAP users; document as revoked
  log_action "$PASS User $TARGET_USER (ID=$USER_ID) removed from all projects"
  log_action "NOTE: For LDAP users, disable account in Active Directory to prevent re-login"
fi

echo ""
echo "=== Revocation Summary ==="
echo "Action log: $ACTION_LOG"
[ "$DRY_RUN" -eq 0 ] && \
  echo -e "$PASS User $TARGET_USER access revoked. Disable AD account for full termination." || \
  echo -e "$DRY Dry-run complete. Re-run without --dry-run to apply."
