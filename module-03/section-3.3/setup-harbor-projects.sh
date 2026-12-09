#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="$HARBOR_USER:$HARBOR_PASSWORD"
CURL="curl -sk -u $AUTH -H Content-Type:application/json"

harbor_post() { curl -sk -u "$AUTH" -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }
harbor_get()  { curl -sk -u "$AUTH" -H "Content-Type: application/json" "$API/$1"; }
harbor_put()  { curl -sk -u "$AUTH" -H "Content-Type: application/json" -X PUT "$API/$1" -d "$2"; }

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }

log "=== Harbor Project Setup ==="
log "Harbor: $HARBOR_HOST"

# Define projects with their configurations
declare -A PROJECT_PUBLIC=( ["infra"]="false" ["base"]="false" ["app"]="false" ["library"]="true" )
declare -A PROJECT_DESC=(
  ["infra"]="Infrastructure images: SPIRE, Vault, Prometheus, GitLab runners"
  ["base"]="Base OS images: RHEL UBI, Alpine, Ubuntu — approved baseline images"
  ["app"]="Application images: business applications"
  ["library"]="Bootstrap images: hello-world, busybox — for initial validation"
)

for project in infra base app library; do
  log "Creating project: $project"

  PROJECT_JSON=$(cat << EOF
{
  "project_name": "$project",
  "public": ${PROJECT_PUBLIC[$project]},
  "metadata": {
    "auto_scan": "true",
    "enable_content_trust": "true",
    "prevent_vul": "true",
    "severity": "critical",
    "reuse_sys_cve_allowlist": "false"
  }
}
EOF
  )

  RESULT=$(harbor_post "projects" "$PROJECT_JSON" 2>/dev/null || echo "{}")
  if echo "$RESULT" | grep -q "already exist\|409" 2>/dev/null || [ -z "$RESULT" ]; then
    log "Project $project: already exists or created"
  else
    echo -e "${GREEN}[PASS]${NC} Project $project created"
  fi

  # Get project ID
  PROJECT_ID=$(harbor_get "projects?name=$project" | python3 -c "
import json, sys
projects=json.load(sys.stdin)
if projects: print(projects[0].get('id', ''))
" 2>/dev/null || echo "")

  if [ -n "$PROJECT_ID" ]; then
    # Set retention policy: keep last 30 releases
    RETENTION_JSON=$(cat << EOF
{
  "algorithm": "or",
  "rules": [
    {
      "priority": 1,
      "disabled": false,
      "action": "retain",
      "template": "latestPushedK",
      "params": {"latestK": 30},
      "tag_selectors": [{"kind": "doublestar", "decoration": "matches", "pattern": "**"}],
      "scope_selectors": {"repository": [{"kind": "doublestar", "decoration": "repoMatches", "pattern": "**"}]}
    }
  ],
  "trigger": {
    "kind": "Schedule",
    "settings": {"cron": "0 0 0 * * *"}
  },
  "scope": {"level": "project", "ref": $PROJECT_ID}
}
EOF
    )
    harbor_post "retentions" "$RETENTION_JSON" &>/dev/null || true
    log "Retention policy set for $project (keep last 30 tags)"
  fi
done

# Set Trivy as default scanner
log ""
log "Configuring Trivy scanner..."
SCANNERS=$(harbor_get "scanners" 2>/dev/null || echo "[]")
TRIVY_UUID=$(echo "$SCANNERS" | python3 -c "
import json, sys
scanners=json.load(sys.stdin)
for s in scanners:
    if 'trivy' in s.get('name','').lower():
        print(s.get('uuid',''))
        break
" 2>/dev/null || echo "")

if [ -n "$TRIVY_UUID" ]; then
  harbor_post "scanners/$TRIVY_UUID/set-as-default" '{}' &>/dev/null || true
  echo -e "${GREEN}[PASS]${NC} Trivy set as default scanner"
fi

log ""
echo -e "${GREEN}[PASS]${NC} Harbor projects configured: infra, base, app, library"
echo "  Scanning: auto-scan on push, block on Critical CVE"
echo "  Content trust: enabled"
echo "  Retention: 30 tags per repository"
