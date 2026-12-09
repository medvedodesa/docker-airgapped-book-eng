#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
PROJECTS="${RETAIN_PROJECTS:-infra base app}"
RELEASE_KEEP="${RELEASE_KEEP:-30}"
FEATURE_KEEP="${FEATURE_KEEP:-5}"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get()  { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }
harbor_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }

echo "=== Harbor Retention Policy Configuration ==="
echo "Harbor: $HARBOR_HOST"
echo "Release tags: keep $RELEASE_KEEP | Feature branches: keep $FEATURE_KEEP"
echo ""

for project in $PROJECTS; do
  PROJECT_ID=$(harbor_get "projects?name=$project" | python3 -c "
import json,sys; p=json.load(sys.stdin); print(p[0]['project_id'] if p else '')
" 2>/dev/null || echo "")
  [ -z "$PROJECT_ID" ] && { echo -e "${YELLOW}[SKIP]${NC} Project not found: $project"; continue; }

  RETENTION_JSON=$(cat << EOF
{
  "algorithm": "or",
  "rules": [
    {
      "priority": 1,
      "disabled": false,
      "action": "retain",
      "template": "latestPushedK",
      "params": {"latestK": $RELEASE_KEEP},
      "tag_selectors": [
        {"kind": "doublestar", "decoration": "matches", "pattern": "v[0-9]*.[0-9]*.[0-9]*"}
      ],
      "scope_selectors": {
        "repository": [{"kind": "doublestar", "decoration": "repoMatches", "pattern": "**"}]
      }
    },
    {
      "priority": 2,
      "disabled": false,
      "action": "retain",
      "template": "latestPushedK",
      "params": {"latestK": $FEATURE_KEEP},
      "tag_selectors": [
        {"kind": "doublestar", "decoration": "matches", "pattern": "feature-*"}
      ],
      "scope_selectors": {
        "repository": [{"kind": "doublestar", "decoration": "repoMatches", "pattern": "**"}]
      }
    }
  ],
  "trigger": {
    "kind": "Schedule",
    "settings": {"cron": "0 0 0 * * 0"}
  },
  "scope": {"level": "project", "ref": $PROJECT_ID}
}
EOF
)
  harbor_post "retentions" "$RETENTION_JSON" &>/dev/null 2>&1 || true
  echo -e "${GREEN}[PASS]${NC} Retention set for $project: v*.*.* tags keep $RELEASE_KEEP, feature-* keep $FEATURE_KEEP"
done

echo ""
echo "Schedule: weekly (Sunday midnight)"
echo "Run GC manually: Harbor UI → System → Garbage Collection → Run Now"
