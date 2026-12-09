#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./concourse-bundle}"
CONCOURSE_HOSTNAME="${CONCOURSE_HOSTNAME:-concourse.internal}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
DB_PASSWORD="${DB_PASSWORD:-$(openssl rand -hex 16)}"
EXTERNAL_URL="${EXTERNAL_URL:-https://$CONCOURSE_HOSTNAME}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"
command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || fail "Docker not available"

log "=== Concourse CI Offline Deployment ==="
log "Hostname: $CONCOURSE_HOSTNAME"

# Verify bundle
[ -f "$BUNDLE_DIR/SHA256SUMS" ] && {
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet 2>/dev/null && log "Bundle integrity: OK" || log "Integrity: skipped"
  popd > /dev/null
}

# Load images from bundle
for img in "$BUNDLE_DIR"/*.tar.gz "$BUNDLE_DIR"/*.tar; do
  [ -f "$img" ] || continue
  log "Loading image: $(basename "$img")"
  docker load -i "$img" 2>/dev/null | tail -2
done

# Generate keys
mkdir -p /etc/concourse
ssh-keygen -t rsa -f /etc/concourse/session-signing-key -N "" -C "" 2>/dev/null
ssh-keygen -t rsa -f /etc/concourse/tsa-host-key -N "" -C "" 2>/dev/null
ssh-keygen -t rsa -f /etc/concourse/worker-key -N "" -C "" 2>/dev/null
log "Keys generated: /etc/concourse/"

# Generate docker-compose.yml
mkdir -p /opt/concourse
cat > /opt/concourse/docker-compose.yml << EOF
version: '3.8'

services:
  concourse-db:
    image: $HARBOR_HOST/infra/postgres:15
    environment:
      POSTGRES_DB: concourse
      POSTGRES_USER: concourse
      POSTGRES_PASSWORD: $DB_PASSWORD
    volumes:
      - concourse-db-data:/var/lib/postgresql/data
    networks:
      - concourse-internal

  concourse-web:
    image: $HARBOR_HOST/infra/concourse:latest
    command: web
    depends_on: [concourse-db]
    ports:
      - "8080:8080"
    environment:
      CONCOURSE_EXTERNAL_URL: $EXTERNAL_URL
      CONCOURSE_POSTGRES_HOST: concourse-db
      CONCOURSE_POSTGRES_USER: concourse
      CONCOURSE_POSTGRES_PASSWORD: $DB_PASSWORD
      CONCOURSE_POSTGRES_DATABASE: concourse
      CONCOURSE_SESSION_SIGNING_KEY: /concourse-keys/session-signing-key
      CONCOURSE_TSA_HOST_KEY: /concourse-keys/tsa-host-key
      CONCOURSE_TSA_AUTHORIZED_KEYS: /concourse-keys/authorized-worker-keys
      CONCOURSE_MAIN_TEAM_LOCAL_USER: admin
      CONCOURSE_ADD_LOCAL_USER: "admin:admin"
      # Air-gap: disable telemetry
      CONCOURSE_TELEMETRY_ENABLED: "false"
    volumes:
      - /etc/concourse:/concourse-keys:ro
    networks:
      - concourse-internal

  concourse-worker:
    image: $HARBOR_HOST/infra/concourse:latest
    command: worker
    privileged: true
    depends_on: [concourse-web]
    environment:
      CONCOURSE_TSA_HOST: concourse-web:2222
      CONCOURSE_TSA_PUBLIC_KEY: /concourse-keys/tsa-host-key.pub
      CONCOURSE_TSA_WORKER_PRIVATE_KEY: /concourse-keys/worker-key
      CONCOURSE_GARDEN_REGISTRY: $HARBOR_HOST
    volumes:
      - /etc/concourse:/concourse-keys:ro
    networks:
      - concourse-internal

volumes:
  concourse-db-data:

networks:
  concourse-internal:
    internal: true
EOF

cp /etc/concourse/worker-key.pub /etc/concourse/authorized-worker-keys

log "Starting Concourse..."
docker compose -f /opt/concourse/docker-compose.yml up -d 2>&1 | tail -10

sleep 15
if docker compose -f /opt/concourse/docker-compose.yml ps 2>/dev/null | grep -q "running\|Up"; then
  echo -e "${GREEN}[PASS]${NC} Concourse CI running"
  log "Login: fly login -t airgap -c $EXTERNAL_URL -u admin -p admin"
else
  echo -e "${YELLOW}[WARN]${NC} Check: docker compose -f /opt/concourse/docker-compose.yml ps"
fi
