#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

GITLAB_URL="${GITLAB_URL:-https://gitlab.internal}"
GITLAB_TOKEN="${GITLAB_TOKEN:-}"
DAYS="${1:-7}"
REPORT="pipeline-access-audit-$(date +%Y%m%d).csv"

[ -z "$GITLAB_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set GITLAB_TOKEN"; exit 1; }

API="$GITLAB_URL/api/v4"
AUTH="-H Private-Token:$GITLAB_TOKEN"
CURL="curl -sk $AUTH"

echo "=== GitLab Pipeline Access Audit ==="
echo "GitLab: $GITLAB_URL | Period: last $DAYS days"
echo ""

echo "timestamp,event_type,author,target,details,ip_address" > "$REPORT"

SINCE=$(date -d "-${DAYS} days" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || \
        date -v "-${DAYS}d" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || \
        date -u +%Y-%m-%dT%H:%M:%SZ)

# Audit events from GitLab API
EVENTS=$($CURL "$API/admin/audit_events?created_after=$SINCE&per_page=100" 2>/dev/null || echo "[]")

echo "$EVENTS" | python3 -c "
import json, sys

events = json.load(sys.stdin)
if not isinstance(events, list):
    print('No events or access denied')
    sys.exit(0)

# Focus on security-relevant events
interesting_types = [
    'change_runner_registration_token',
    'change_ci_cd_settings',
    'user_added_to_group',
    'user_added_to_project',
    'member_updated',
    'project_variable_create',
    'project_variable_update',
    'project_variable_destroy',
    'group_variable_create',
    'deploy_key_add',
    'personal_access_token_create',
]

findings = 0
for event in events:
    event_type = event.get('entity_type', event.get('action_name', 'unknown'))
    author = event.get('author_name', 'unknown')
    target = event.get('target_details', event.get('target_title', ''))
    ip = event.get('ip_address', '')
    ts = event.get('created_at', '')
    details = event.get('details', {})
    if isinstance(details, dict):
        details = str(details)[:100]

    if any(t in event_type for t in interesting_types) or \
       any(t in str(event.get('details',{})) for t in ['runner', 'variable', 'secret', 'token']):
        print(f'  AUDIT: {ts[:19]} | {author:20s} | {event_type:35s} | {target[:30]}')
        findings += 1

print(f'\\nSecurity-relevant events: {findings} (of {len(events)} total)')
" 2>/dev/null || echo "Cannot parse events"

# Check CI/CD variable changes
echo ""
echo "--- CI/CD Variable Changes (last $DAYS days) ---"
PROJECTS=$($CURL "$API/projects?membership=true&per_page=20" 2>/dev/null | \
  python3 -c "import json,sys; [print(p['id'],p['path_with_namespace']) for p in json.load(sys.stdin) if isinstance(json.load(open('/dev/stdin')), list)]" 2>/dev/null || echo "") || true

echo ""
echo "Report: $REPORT"
echo "For detailed audit: $GITLAB_URL/admin/audit_log"
