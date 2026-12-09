#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

SERVICE_NAME="${1:-}"
NEW_IMAGE="${2:-}"
COMPOSE_FILE="${COMPOSE_FILE:-docker-compose.yml}"
HEALTHCHECK_URL="${HEALTHCHECK_URL:-}"
HEALTHCHECK_RETRIES="${HEALTHCHECK_RETRIES:-10}"
ROLLBACK_ON_FAIL="${ROLLBACK_ON_FAIL:-true}"

usage() {
  echo "Usage: $0 <service-name> <new-image>"
  echo "  HEALTHCHECK_URL: endpoint to verify health after update"
  exit 1
}
[ -z "$SERVICE_NAME" ] || [ -z "$NEW_IMAGE" ] && usage

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1"; }

log "=== Rolling Update: $SERVICE_NAME → $NEW_IMAGE ==="

# Get current image for rollback
CURRENT_IMAGE=$(docker inspect "${SERVICE_NAME}" --format '{{.Config.Image}}' 2>/dev/null || echo "")
log "Current image: ${CURRENT_IMAGE:-unknown}"
log "New image:     $NEW_IMAGE"

rollback() {
  if [ -n "$CURRENT_IMAGE" ]; then
    fail "Rolling back to: $CURRENT_IMAGE"
    if [ -f "$COMPOSE_FILE" ]; then
      docker compose -f "$COMPOSE_FILE" up -d "$SERVICE_NAME" 2>/dev/null || \
        docker pull "$CURRENT_IMAGE" && docker run -d --name "$SERVICE_NAME" "$CURRENT_IMAGE"
    else
      docker stop "$SERVICE_NAME" 2>/dev/null || true
      docker run -d --name "${SERVICE_NAME}_rollback" "$CURRENT_IMAGE"
    fi
    echo -e "${YELLOW}[WARN]${NC} Rollback complete — investigate new image before retrying"
  fi
  exit 1
}

# Pull new image
log "Pulling new image..."
docker pull "$NEW_IMAGE" 2>/dev/null || { fail "Cannot pull $NEW_IMAGE"; exit 1; }

if [ -f "$COMPOSE_FILE" ]; then
  # Docker Compose path
  log "Updating via docker-compose..."
  # Update image in compose environment
  export NEW_IMAGE
  sed -i "s|image:.*${SERVICE_NAME}.*|image: $NEW_IMAGE|" "$COMPOSE_FILE" 2>/dev/null || true

  docker compose -f "$COMPOSE_FILE" up -d --no-deps "$SERVICE_NAME" 2>&1 | tail -5
else
  # Standalone container path
  log "Stopping current container..."
  docker stop "$SERVICE_NAME" 2>/dev/null || true
  docker rename "$SERVICE_NAME" "${SERVICE_NAME}_old" 2>/dev/null || true

  log "Starting new container..."
  # Preserve current container's run options
  docker run -d --name "$SERVICE_NAME" "$NEW_IMAGE" 2>/dev/null || {
    fail "New container failed to start"
    docker rename "${SERVICE_NAME}_old" "$SERVICE_NAME" 2>/dev/null || true
    docker start "$SERVICE_NAME" 2>/dev/null || true
    [ "$ROLLBACK_ON_FAIL" = "true" ] && rollback
    exit 1
  }
fi

# Health check
log "Waiting for service health..."
HEALTHY=false
for i in $(seq 1 "$HEALTHCHECK_RETRIES"); do
  if [ -n "$HEALTHCHECK_URL" ]; then
    if curl -sk --max-time 5 -o /dev/null -w "%{http_code}" "$HEALTHCHECK_URL" 2>/dev/null | grep -qE "^[23]"; then
      HEALTHY=true; break
    fi
  else
    if docker inspect "$SERVICE_NAME" --format '{{.State.Status}}' 2>/dev/null | grep -q "running"; then
      HEALTHY=true; break
    fi
  fi
  sleep 3
done

if [ "$HEALTHY" = "true" ]; then
  echo -e "${GREEN}[PASS]${NC} Rolling update complete: $SERVICE_NAME → $NEW_IMAGE"
  docker rm -f "${SERVICE_NAME}_old" 2>/dev/null || true
else
  fail "Health check failed after $HEALTHCHECK_RETRIES attempts"
  [ "$ROLLBACK_ON_FAIL" = "true" ] && rollback
  exit 1
fi
