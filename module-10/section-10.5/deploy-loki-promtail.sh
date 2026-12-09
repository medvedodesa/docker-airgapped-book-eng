#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
CONFIG_REPO="${CONFIG_REPO:-/opt/monitoring-config}"
LOKI_HOST="${LOKI_HOST:-loki.internal}"
LOKI_PORT="${LOKI_PORT:-3100}"
DATA_DIR="${DATA_DIR:-/var/lib/monitoring}"
HOSTS_FILE="${HOSTS_FILE:-./infrastructure-hosts.txt}"
COMPOSE_DIR="${COMPOSE_DIR:-/opt/monitoring}"
SSH_USER="${SSH_USER:-root}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
pass() { echo -e "${GREEN}[PASS]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

log "=== Loki + Promtail Deployment ==="

mkdir -p "$CONFIG_REPO/loki" "$DATA_DIR/loki"

# Generate Loki config
cat > "$CONFIG_REPO/loki/loki-config.yml" << EOF
auth_enabled: false

server:
  http_listen_port: $LOKI_PORT
  grpc_listen_port: 9096
  log_level: info

ingester:
  wal:
    enabled: true
    dir: /loki/wal
  lifecycler:
    ring:
      kvstore:
        store: inmemory
      replication_factor: 1

schema_config:
  configs:
    - from: 2024-01-01
      store: boltdb-shipper
      object_store: filesystem
      schema: v12
      index:
        prefix: loki_index_
        period: 24h

storage_config:
  boltdb_shipper:
    active_index_directory: /loki/index
    cache_location: /loki/index_cache
    shared_store: filesystem
  filesystem:
    directory: /loki/chunks

compactor:
  working_directory: /loki/compactor
  shared_store: filesystem
  compaction_interval: 10m
  retention_enabled: true
  retention_delete_delay: 2h
  retention_delete_worker_count: 150

limits_config:
  retention_period: 8760h    # 365 days default (FISMA requirement)
  ingestion_rate_mb: 64
  ingestion_burst_size_mb: 128
  max_query_parallelism: 32

query_range:
  results_cache:
    cache:
      embedded_cache:
        enabled: true
        max_size_mb: 100
EOF
pass "Loki config: $CONFIG_REPO/loki/loki-config.yml"

# Generate Promtail config template (per-host)
cat > "$CONFIG_REPO/promtail/promtail-config.yml.tpl" << 'EOF'
server:
  http_listen_port: 9080
  grpc_listen_port: 0

positions:
  filename: /tmp/positions.yaml

clients:
  - url: http://LOKI_HOST:LOKI_PORT/loki/api/v1/push

scrape_configs:
  # Docker container logs via Docker socket
  - job_name: docker
    docker_sd_configs:
      - host: unix:///var/run/docker.sock
        refresh_interval: 5s
    relabel_configs:
      - source_labels: [__meta_docker_container_name]
        target_label: container
      - source_labels: [__meta_docker_container_label_com_docker_compose_service]
        target_label: service
      - replacement: HOSTNAME
        target_label: hostname

  # System logs
  - job_name: syslog
    static_configs:
      - targets: [localhost]
        labels:
          job: syslog
          hostname: HOSTNAME
          __path__: /var/log/syslog

  # Vault audit logs (security requirement: retain 365d)
  - job_name: vault-audit
    static_configs:
      - targets: [localhost]
        labels:
          job: vault
          log_type: audit
          hostname: HOSTNAME
          __path__: /var/log/vault/audit.log
    pipeline_stages:
      - json:
          expressions:
            type: type
            auth_type: auth.display_name
      - labels:
          type:
          auth_type:

  # Docker daemon logs
  - job_name: docker-daemon
    static_configs:
      - targets: [localhost]
        labels:
          job: docker-daemon
          hostname: HOSTNAME
          __path__: /var/log/docker*.log
EOF

# Deploy Promtail to all infrastructure hosts
log ""
log "Deploying Promtail to infrastructure hosts..."
DEPLOYED=0; FAILED=0

while IFS=' ' read -r host _; do
  [[ "$host" =~ ^#.*$ ]] || [ -z "$host" ] && continue

  SSH_CMD="ssh -o BatchMode=yes -o ConnectTimeout=10 $SSH_USER@$host"
  RESULT=$($SSH_CMD bash << REMOTE
set -e
mkdir -p /etc/promtail

# Generate host-specific config from template
sed 's/LOKI_HOST/$LOKI_HOST/g; s/LOKI_PORT/$LOKI_PORT/g; s/HOSTNAME/$(hostname)/g' \
  /dev/stdin > /etc/promtail/config.yml << 'TPLEOF'
$(cat "$CONFIG_REPO/promtail/promtail-config.yml.tpl")
TPLEOF

docker pull $HARBOR_HOST/monitoring/grafana/promtail:2.9.7 2>/dev/null
docker rm -f promtail 2>/dev/null || true
docker run -d \\
  --name promtail \\
  --restart unless-stopped \\
  -v /etc/promtail/config.yml:/etc/promtail/config.yml:ro \\
  -v /var/run/docker.sock:/var/run/docker.sock:ro \\
  -v /var/log:/var/log:ro \\
  $HARBOR_HOST/monitoring/grafana/promtail:2.9.7 \\
  -config.file=/etc/promtail/config.yml

echo DEPLOYED
REMOTE
  2>/dev/null || echo FAILED)

  if echo "$RESULT" | grep -q DEPLOYED; then
    pass "$host: Promtail deployed"
    ((DEPLOYED++))
  else
    echo -e "${RED}[FAIL]${NC} $host: Promtail deployment failed"
    ((FAILED++))
  fi
done < "${HOSTS_FILE:-/dev/null}"

# Also run locally if this is a monitoring host
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  mkdir -p "$CONFIG_REPO/promtail"
  if [ ! -f "$CONFIG_REPO/promtail/promtail-config.yml" ]; then
    sed "s/LOKI_HOST/$LOKI_HOST/g; s/LOKI_PORT/$LOKI_PORT/g; s/HOSTNAME/$(hostname)/g" \
      "$CONFIG_REPO/promtail/promtail-config.yml.tpl" > "$CONFIG_REPO/promtail/promtail-config.yml"
  fi
fi

log ""
log "=== Deployment Summary ==="
log "Promtail deployed: $DEPLOYED hosts | Failed: $FAILED"
log ""
log "Verify log streams:"
log "  LogQL: count by (hostname) (count_over_time({job=~\".+\"} [10m]))"
[ "$FAILED" -gt 0 ] && exit 1 || exit 0
