#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
BLOCK_SEVERITY="${BLOCK_SEVERITY:-critical}"
PROJECTS="${SCAN_PROJECTS:-infra base app}"
FINDINGS=0

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get()  { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }
harbor_put()  { curl -sk $AUTH -H "Content-Type: application/json" -X PUT "$API/$1" -d "$2"; }
harbor_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }

log() { echo -e "$1"; }

log "=== Harbor Scanning Policy Configuration ==="
log "Harbor: $HARBOR_HOST | Block on: $BLOCK_SEVERITY"
log ""

# Get Trivy scanner UUID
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
  # Set Trivy as default scanner
  harbor_put "scanners/$TRIVY_UUID/set-as-default" '{}' &>/dev/null || true
  log "$PASS Trivy set as default scanner"
else
  log "$WARN Trivy scanner not found — install Trivy adapter first"
  ((FINDINGS++))
fi

# Configure per-project scanning policy
for project in $PROJECTS; do
  log ""
  log "--- Configuring project: $project ---"

  # Get project metadata
  PROJECT_DATA=$(harbor_get "projects?name=$project" 2>/dev/null | python3 -c "
import json, sys
p=json.load(sys.stdin)
print(p[0]['project_id'] if p else '')
" 2>/dev/null || echo "")

  [ -z "$PROJECT_DATA" ] && { log "$WARN Project $project not found — skipping"; continue; }

  # Update project metadata for scanning policies
  CONFIG_JSON=$(cat << EOF
{
  "metadata": {
    "auto_scan": "true",
    "enable_content_trust": "true",
    "prevent_vul": "true",
    "severity": "$BLOCK_SEVERITY",
    "reuse_sys_cve_allowlist": "false"
  }
}
EOF
  )

  RESULT=$(harbor_put "projects/$project" "$CONFIG_JSON" 2>/dev/null || echo "error")
  if [ "$RESULT" = "" ] || [ "$RESULT" = "null" ]; then
    log "$PASS $project: auto-scan=true, prevent_vul=true, severity=$BLOCK_SEVERITY"
  else
    log "$FAIL $project: update failed — $RESULT"
    ((FINDINGS++))
  fi
done

# Policy check mode: verify current state
log ""
log "--- Policy Verification ---"
for project in $PROJECTS; do
  METADATA=$(harbor_get "projects?name=$project" 2>/dev/null | python3 -c "
import json, sys
projects=json.load(sys.stdin)
if projects:
    m=projects[0].get('metadata',{})
    auto_scan=m.get('auto_scan','false')
    prevent=m.get('prevent_vul','false')
    severity=m.get('severity','none')
    print(f'{auto_scan},{prevent},{severity}')
" 2>/dev/null || echo ",,")

  IFS=',' read -r auto_scan prevent_vul severity <<< "$METADATA"
  if [ "$auto_scan" = "true" ] && [ "$prevent_vul" = "true" ] && [ "$severity" = "$BLOCK_SEVERITY" ]; then
    log "$PASS $project: scan=auto, block=$severity"
  else
    log "$FAIL $project: scan=$auto_scan, prevent=$prevent_vul, severity=$severity (expected block=$BLOCK_SEVERITY)"
    ((FINDINGS++))
  fi
done

log ""
log "=== Summary ==="
[ "$FINDINGS" -eq 0 ] && log "$PASS All projects configured" || \
  log "$FAIL $FINDINGS issue(s) in scanning policy configuration"
exit "$FINDINGS"
