#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
CONFIG_REPO="${CONFIG_REPO:-/opt/monitoring-config}"
COMPOSE_DIR="${COMPOSE_DIR:-/opt/monitoring}"
PROMETHEUS_PORT="${PROMETHEUS_PORT:-9090}"
ALERTMANAGER_PORT="${ALERTMANAGER_PORT:-9093}"
GRAFANA_PORT="${GRAFANA_PORT:-3000}"
LOKI_PORT="${LOKI_PORT:-3100}"
DATA_DIR="${DATA_DIR:-/var/lib/monitoring}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

log "=== Monitoring Stack Deployment ==="
log "Config: $CONFIG_REPO | Harbor: $HARBOR_HOST"

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || fail "Docker not available"

# Verify configuration source
if [ ! -d "$CONFIG_REPO" ]; then
  warn "Config repo not found at $CONFIG_REPO — creating minimal config"
  mkdir -p "$CONFIG_REPO/prometheus" "$CONFIG_REPO/alertmanager" "$CONFIG_REPO/grafana/provisioning"

  # Minimal Prometheus config
  cat > "$CONFIG_REPO/prometheus/prometheus.yml" << 'EOF'
global:
  scrape_interval: 15s
  evaluation_interval: 15s
  external_labels:
    enclave: 'airgap'

rule_files:
  - /etc/prometheus/rules/*.yml

alerting:
  alertmanagers:
    - static_configs:
        - targets: ['alertmanager:9093']

scrape_configs:
  - job_name: 'prometheus'
    static_configs:
      - targets: ['localhost:9090']

  - job_name: 'node'
    file_sd_configs:
      - files: ['/etc/prometheus/targets/nodes/*.yml']
        refresh_interval: 30s

  - job_name: 'docker'
    file_sd_configs:
      - files: ['/etc/prometheus/targets/docker/*.yml']
        refresh_interval: 30s
EOF

  # Minimal Alertmanager config
  cat > "$CONFIG_REPO/alertmanager/alertmanager.yml" << 'EOF'
global:
  resolve_timeout: 5m

route:
  group_by: ['alertname', 'severity']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  receiver: 'siem-webhook'

receivers:
  - name: 'siem-webhook'
    webhook_configs:
      - url: 'http://siem.internal:5000/alerts'
        send_resolved: true
        # Air-gap: no external email/Slack integrations

inhibit_rules:
  - source_match:
      severity: 'critical'
    target_match:
      severity: 'warning'
    equal: ['alertname', 'host']
EOF
fi

mkdir -p "$COMPOSE_DIR" "$DATA_DIR"/{prometheus,grafana,loki,alertmanager}
chmod 777 "$DATA_DIR/grafana"  # Grafana needs write access

# Generate docker-compose.yml
cat > "$COMPOSE_DIR/docker-compose.yml" << EOF
version: '3.8'

networks:
  monitoring:
    internal: true
  exporters:
    internal: true

volumes:
  prometheus-data:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: $DATA_DIR/prometheus
  grafana-data:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: $DATA_DIR/grafana
  loki-data:
    driver: local
    driver_opts:
      type: none
      o: bind
      device: $DATA_DIR/loki

services:
  prometheus:
    image: $HARBOR_HOST/monitoring/prom/prometheus:v2.51.2
    container_name: prometheus
    restart: unless-stopped
    ports:
      - "$PROMETHEUS_PORT:9090"
    volumes:
      - $CONFIG_REPO/prometheus:/etc/prometheus:ro
      - prometheus-data:/prometheus
    command:
      - '--config.file=/etc/prometheus/prometheus.yml'
      - '--storage.tsdb.path=/prometheus'
      - '--storage.tsdb.retention.time=90d'
      - '--web.enable-lifecycle'
      - '--web.enable-admin-api'
    networks: [monitoring]
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:9090/-/healthy"]
      interval: 10s
      timeout: 5s
      retries: 5

  alertmanager:
    image: $HARBOR_HOST/monitoring/prom/alertmanager:v0.27.0
    container_name: alertmanager
    restart: unless-stopped
    ports:
      - "$ALERTMANAGER_PORT:9093"
    volumes:
      - $CONFIG_REPO/alertmanager:/etc/alertmanager:ro
      - $DATA_DIR/alertmanager:/alertmanager
    command:
      - '--config.file=/etc/alertmanager/alertmanager.yml'
      - '--storage.path=/alertmanager'
    networks: [monitoring]
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:9093/-/healthy"]
      interval: 10s
      timeout: 5s
      retries: 5

  grafana:
    image: $HARBOR_HOST/monitoring/grafana/grafana:10.4.2
    container_name: grafana
    restart: unless-stopped
    ports:
      - "$GRAFANA_PORT:3000"
    volumes:
      - $CONFIG_REPO/grafana/provisioning:/etc/grafana/provisioning:ro
      - grafana-data:/var/lib/grafana
    environment:
      - GF_ANALYTICS_REPORTING_ENABLED=false
      - GF_ANALYTICS_CHECK_FOR_UPDATES=false
      - GF_SECURITY_DISABLE_GRAVATAR=true
      - GF_USERS_ALLOW_SIGN_UP=false
      - GF_AUTH_ANONYMOUS_ENABLED=false
      - GF_SERVER_DOMAIN=grafana.internal
    networks: [monitoring]
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:3000/api/health"]
      interval: 10s
      timeout: 5s
      retries: 10

  loki:
    image: $HARBOR_HOST/monitoring/grafana/loki:2.9.7
    container_name: loki
    restart: unless-stopped
    ports:
      - "$LOKI_PORT:3100"
    volumes:
      - $CONFIG_REPO/loki:/etc/loki:ro
      - loki-data:/loki
    command: -config.file=/etc/loki/loki-config.yml
    networks: [monitoring]
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:3100/ready"]
      interval: 15s
      timeout: 5s
      retries: 10
EOF

# Start stack
log "Starting monitoring stack..."
docker compose -f "$COMPOSE_DIR/docker-compose.yml" up -d 2>&1 | tail -15

# Wait for all services
log "Waiting for health checks..."
SERVICES=("prometheus:$PROMETHEUS_PORT/-/healthy" "alertmanager:$ALERTMANAGER_PORT/-/healthy" "grafana:$GRAFANA_PORT/api/health")
ALL_HEALTHY=true

for svc_check in "${SERVICES[@]}"; do
  SVC="${svc_check%%:*}"
  ENDPOINT="${svc_check#*:}"
  RETRIES=20
  while [ "$RETRIES" -gt 0 ]; do
    if curl -sk --max-time 3 -o /dev/null -w "%{http_code}" "http://localhost:$ENDPOINT" 2>/dev/null | grep -qE "^2"; then
      echo -e "${GREEN}[PASS]${NC} $SVC: healthy"
      break
    fi
    sleep 3; ((RETRIES--))
  done
  [ "$RETRIES" -eq 0 ] && { echo -e "${YELLOW}[WARN]${NC} $SVC: health check timed out"; ALL_HEALTHY=false; }
done

log ""
log "=== Monitoring Stack Status ==="
docker compose -f "$COMPOSE_DIR/docker-compose.yml" ps 2>/dev/null

echo ""
echo "Prometheus:   http://$(hostname):$PROMETHEUS_PORT"
echo "Alertmanager: http://$(hostname):$ALERTMANAGER_PORT"
echo "Grafana:      http://$(hostname):$GRAFANA_PORT"
echo "Loki:         http://$(hostname):$LOKI_PORT"
