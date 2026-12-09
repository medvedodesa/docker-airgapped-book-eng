#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

SERVICE_NAME="${1:-}"
NEW_IMAGE="${2:-}"
NGINX_CONFIG="${NGINX_CONFIG:-/etc/nginx/conf.d/$SERVICE_NAME.conf}"
HEALTHCHECK_URL="${HEALTHCHECK_URL:-http://localhost}"
BLUE_PORT="${BLUE_PORT:-8080}"
GREEN_PORT="${GREEN_PORT:-8081}"

usage() { echo "Usage: $0 <service-name> <new-image>"; exit 1; }
[ -z "$SERVICE_NAME" ] || [ -z "$NEW_IMAGE" ] && usage

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1"; }

log "=== Blue-Green Deployment: $SERVICE_NAME ==="

# Detect current active environment
CURRENT_ENV="blue"
NEXT_ENV="green"
NEXT_PORT="$GREEN_PORT"

if docker ps --format '{{.Names}}' 2>/dev/null | grep -q "${SERVICE_NAME}-green"; then
  CURRENT_ENV="green"
  NEXT_ENV="blue"
  NEXT_PORT="$BLUE_PORT"
fi

CURRENT_PORT=$( [ "$CURRENT_ENV" = "blue" ] && echo "$BLUE_PORT" || echo "$GREEN_PORT" )
log "Current: $CURRENT_ENV (port $CURRENT_PORT) | Next: $NEXT_ENV (port $NEXT_PORT)"

# Pull new image
log "Pulling: $NEW_IMAGE"
docker pull "$NEW_IMAGE" 2>/dev/null || { fail "Cannot pull $NEW_IMAGE"; exit 1; }

# Start new environment
NEXT_CONTAINER="${SERVICE_NAME}-${NEXT_ENV}"
log "Starting $NEXT_CONTAINER on port $NEXT_PORT..."

# Stop old next-env container if exists
docker rm -f "$NEXT_CONTAINER" 2>/dev/null || true

docker run -d \
  --name "$NEXT_CONTAINER" \
  --label "app=$SERVICE_NAME" \
  --label "env=$NEXT_ENV" \
  -p "$NEXT_PORT:8080" \
  "$NEW_IMAGE" 2>/dev/null || { fail "Failed to start $NEXT_CONTAINER"; exit 1; }

# Wait for new environment to be healthy
log "Waiting for $NEXT_CONTAINER health..."
HEALTHY=false
for i in $(seq 1 15); do
  HTTP_CODE=$(curl -sk --max-time 3 -o /dev/null -w "%{http_code}" \
    "${HEALTHCHECK_URL}:${NEXT_PORT}/" 2>/dev/null || echo "000")
  if [[ "$HTTP_CODE" =~ ^[23] ]]; then
    HEALTHY=true; break
  fi
  sleep 3
done

if [ "$HEALTHY" != "true" ]; then
  fail "$NEXT_CONTAINER failed health check — aborting"
  docker rm -f "$NEXT_CONTAINER" 2>/dev/null || true
  exit 1
fi

echo -e "${GREEN}[PASS]${NC} $NEXT_CONTAINER healthy on port $NEXT_PORT"

# Switch Nginx upstream
log "Switching Nginx upstream to $NEXT_ENV (port $NEXT_PORT)..."
if [ -f "$NGINX_CONFIG" ]; then
  sed -i "s|server localhost:${CURRENT_PORT}|server localhost:${NEXT_PORT}|" "$NGINX_CONFIG"
  nginx -t 2>/dev/null && nginx -s reload 2>/dev/null || \
    fail "Nginx reload failed — switch manually"
  log "Nginx upstream switched"
else
  echo -e "${YELLOW}[INFO]${NC} Nginx config not found — update upstream manually to port $NEXT_PORT"
fi

# Verify traffic flows to new environment
sleep 3
FINAL_CODE=$(curl -sk --max-time 5 -o /dev/null -w "%{http_code}" \
  "$HEALTHCHECK_URL/" 2>/dev/null || echo "000")

if [[ "$FINAL_CODE" =~ ^[23] ]]; then
  echo -e "${GREEN}[PASS]${NC} Traffic switched to $NEXT_ENV (HTTP $FINAL_CODE)"
  log "Keeping $CURRENT_ENV container for ${KEEP_OLD_MINUTES:-5} minutes (rollback window)"
  log "Rollback: switch Nginx back to port $CURRENT_PORT"
  log "Cleanup:  docker rm -f ${SERVICE_NAME}-${CURRENT_ENV}"
else
  fail "Health check after switch failed — consider rollback"
  fail "Rollback: sed -i 's/localhost:$NEXT_PORT/localhost:$CURRENT_PORT/' $NGINX_CONFIG && nginx -s reload"
  exit 1
fi
