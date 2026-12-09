#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
FAILURES=0

log() { echo -e "$1"; }

CURL_OPTS="-sk --max-time 10"
[ -n "$HARBOR_PASSWORD" ] && AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD" || AUTH=""

log "=== Harbor Health Check ==="
log "Harbor: https://$HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Check 1: HTTPS connectivity
log "--- Check 1: HTTPS Connectivity ---"
HTTP_CODE=$(curl $CURL_OPTS -o /dev/null -w "%{http_code}" "https://$HARBOR_HOST/health" 2>/dev/null || echo "000")
if [ "$HTTP_CODE" = "200" ]; then
  log "$PASS HTTPS /health endpoint: HTTP $HTTP_CODE"
else
  log "$FAIL HTTPS /health unreachable: HTTP $HTTP_CODE"
  ((FAILURES++))
fi

# Check 2: API health endpoint
log ""
log "--- Check 2: Component Health (API) ---"
HEALTH_JSON=$(curl $CURL_OPTS $AUTH "https://$HARBOR_HOST/api/v2.0/health" 2>/dev/null || echo "{}")

COMPONENTS=$(echo "$HEALTH_JSON" | python3 -c "
import json, sys
try:
  d = json.load(sys.stdin)
  for comp in d.get('components', []):
    print(comp.get('name','unknown'), comp.get('status','unknown'))
except:
  pass
" 2>/dev/null || echo "")

if [ -z "$COMPONENTS" ]; then
  log "$FAIL Cannot parse health API response — Harbor API may be down"
  ((FAILURES++))
else
  UNHEALTHY=0
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    COMP_NAME=$(echo "$line" | awk '{print $1}')
    COMP_STATUS=$(echo "$line" | awk '{print $2}')
    if [ "$COMP_STATUS" = "healthy" ]; then
      log "$PASS $COMP_NAME: $COMP_STATUS"
    else
      log "$FAIL $COMP_NAME: $COMP_STATUS"
      ((UNHEALTHY++))
      ((FAILURES++))
    fi
  done <<< "$COMPONENTS"
fi

# Check 3: Docker registry API (v2)
log ""
log "--- Check 3: Registry API (v2) ---"
REG_CODE=$(curl $CURL_OPTS $AUTH -o /dev/null -w "%{http_code}" \
  "https://$HARBOR_HOST/v2/" 2>/dev/null || echo "000")
if [[ "$REG_CODE" =~ ^(200|401)$ ]]; then
  log "$PASS Registry API v2: HTTP $REG_CODE (accessible)"
else
  log "$FAIL Registry API v2: HTTP $REG_CODE"
  ((FAILURES++))
fi

# Check 4: Harbor containers (if running locally)
log ""
log "--- Check 4: Harbor Compose Services ---"
if [ -f "/opt/harbor/docker-compose.yml" ] || [ -f "/data/harbor/docker-compose.yml" ]; then
  HARBOR_DIR=$(dirname "$(find /opt/harbor /data/harbor -name "docker-compose.yml" 2>/dev/null | head -1)")
  UNHEALTHY_CONTAINERS=$(docker compose -f "$HARBOR_DIR/docker-compose.yml" ps 2>/dev/null | \
    grep -v "running\|Up" | grep -v "^NAME" | grep -v "^$" || true)
  if [ -z "$UNHEALTHY_CONTAINERS" ]; then
    log "$PASS All Harbor containers running"
  else
    log "$FAIL Unhealthy Harbor containers:"
    echo "$UNHEALTHY_CONTAINERS"
    ((FAILURES++))
  fi
else
  log "$WARN Harbor compose file not found locally — skipping container check"
fi

log ""
log "=== Summary ==="
if [ "$FAILURES" -eq 0 ]; then
  log "$PASS Harbor health check: all components healthy"
  exit 0
else
  log "$FAIL Harbor health check: $FAILURES issue(s)"
  exit 1
fi
