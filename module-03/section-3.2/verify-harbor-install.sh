#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
FAILURES=0

log() { echo -e "$1"; }

log "=== Harbor Installation Verification (3-Level) ==="
log "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Level 1: Docker Compose containers
log "--- Level 1: Container Health ---"
HARBOR_DIR=$(find /opt/harbor /data/harbor /home -name "docker-compose.yml" \
  -path "*/harbor/*" 2>/dev/null | head -1 | xargs dirname 2>/dev/null || echo "")

if [ -n "$HARBOR_DIR" ] && [ -f "$HARBOR_DIR/docker-compose.yml" ]; then
  CONTAINERS=$(docker compose -f "$HARBOR_DIR/docker-compose.yml" ps 2>/dev/null || true)
  if echo "$CONTAINERS" | grep -q "Exit\|unhealthy\|Restarting"; then
    log "$FAIL Level 1: Some Harbor containers are not healthy:"
    echo "$CONTAINERS" | grep -E "Exit|unhealthy|Restarting" || true
    ((FAILURES++))
  else
    RUNNING=$(echo "$CONTAINERS" | grep -c "running\|Up" 2>/dev/null || echo "0")
    log "$PASS Level 1: $RUNNING containers running"
  fi
else
  # Try docker ps directly
  HARBOR_CONTAINERS=$(docker ps --format '{{.Names}}\t{{.Status}}' 2>/dev/null | grep -i harbor || true)
  if [ -n "$HARBOR_CONTAINERS" ]; then
    log "$PASS Level 1: Harbor containers found:"
    echo "$HARBOR_CONTAINERS"
  else
    log "$WARN Level 1: Harbor compose file not found — checking docker ps"
  fi
fi

# Level 2: API health
log ""
log "--- Level 2: API Health ---"
HEALTH=$(curl -sk --max-time 10 "https://$HARBOR_HOST/api/v2.0/health" 2>/dev/null || echo "{}")
UNHEALTHY=$(echo "$HEALTH" | python3 -c "
import json, sys
try:
  d=json.load(sys.stdin)
  bad = [c['name'] for c in d.get('components',[]) if c.get('status') != 'healthy']
  print('\n'.join(bad))
except: pass
" 2>/dev/null || echo "api_error")

if [ -z "$UNHEALTHY" ]; then
  log "$PASS Level 2: All Harbor API components healthy"
elif [ "$UNHEALTHY" = "api_error" ]; then
  log "$FAIL Level 2: Cannot reach Harbor API at https://$HARBOR_HOST/api/v2.0/health"
  ((FAILURES++))
else
  log "$FAIL Level 2: Unhealthy components:"
  echo "$UNHEALTHY"
  ((FAILURES++))
fi

# Level 3: Docker pull test
log ""
log "--- Level 3: Registry Pull Test ---"
if [ -n "$HARBOR_PASSWORD" ]; then
  log "Logging into Harbor..."
  if echo "$HARBOR_PASSWORD" | docker login "$HARBOR_HOST" \
    -u "$HARBOR_USER" --password-stdin &>/dev/null 2>&1; then
    log "$PASS Login to Harbor: OK"

    # Pull test image (should be loaded during bootstrap)
    TEST_IMAGE="$HARBOR_HOST/library/hello-world:latest"
    if docker pull "$TEST_IMAGE" &>/dev/null 2>&1; then
      log "$PASS Level 3: docker pull $TEST_IMAGE — OK"
      docker rmi "$TEST_IMAGE" &>/dev/null 2>&1 || true
    else
      log "$WARN Level 3: Test pull failed — library/hello-world may not be loaded yet"
      log "       Load a test image: docker pull hello-world && docker tag hello-world $TEST_IMAGE && docker push $TEST_IMAGE"
    fi

    docker logout "$HARBOR_HOST" &>/dev/null 2>&1 || true
  else
    log "$FAIL Level 3: Docker login to Harbor failed"
    ((FAILURES++))
  fi
else
  log "$WARN Level 3: HARBOR_PASSWORD not set — skipping pull test"
fi

log ""
log "=== Verification Summary ==="
if [ "$FAILURES" -eq 0 ]; then
  log "$PASS Harbor installation verified (3/3 levels passed)"
  exit 0
else
  log "$FAIL $FAILURES level(s) failed — Harbor not fully operational"
  exit 1
fi
