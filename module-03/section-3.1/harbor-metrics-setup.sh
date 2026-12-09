#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_YAML="${HARBOR_YAML:-/opt/harbor/harbor.yml}"
PROMETHEUS_CONFIG="${PROMETHEUS_CONFIG:-/etc/prometheus/prometheus.yml}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
METRICS_PORT="${METRICS_PORT:-9090}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

log "=== Harbor Metrics Setup ==="

# Enable metrics in harbor.yml
log "Configuring harbor.yml metrics endpoint..."
if [ -f "$HARBOR_YAML" ]; then
  if grep -q "^metric:" "$HARBOR_YAML"; then
    log "Metrics section already present in harbor.yml"
  else
    cat >> "$HARBOR_YAML" << EOF

metric:
  enabled: true
  port: $METRICS_PORT
  path: /metrics
EOF
    log "Added metrics block to harbor.yml"
  fi
  # Enable the metrics field if it exists
  sed -i 's/^  enabled: false/  enabled: true/' "$HARBOR_YAML" || true
else
  warn "harbor.yml not found at $HARBOR_YAML — metrics section not updated"
fi

# Add Harbor scrape config to Prometheus
log "Configuring Prometheus scrape target..."
SCRAPE_CONFIG="$PROMETHEUS_CONFIG.d/harbor.yml"
mkdir -p "$(dirname "$SCRAPE_CONFIG")"

cat > "${PROMETHEUS_CONFIG%.*}-harbor-scrape.yml" << EOF
# Harbor metrics scrape config
# Add this to your prometheus.yml scrape_configs section or use file_sd

scrape_configs:
  - job_name: 'harbor'
    scrape_interval: 30s
    scheme: https
    tls_config:
      insecure_skip_verify: false
      # ca_file: /etc/prometheus/certs/harbor-ca.crt
    static_configs:
      - targets: ['$HARBOR_HOST:$METRICS_PORT']
        labels:
          environment: 'production'
          component: 'harbor'

  - job_name: 'harbor-registry'
    scrape_interval: 30s
    scheme: https
    tls_config:
      insecure_skip_verify: false
    metrics_path: /metrics
    static_configs:
      - targets: ['$HARBOR_HOST:5001']

alerting:
  alertmanager_configs:
    - static_configs:
        - targets: ['alertmanager.internal:9093']
EOF

log "Prometheus scrape config saved"

# Add Alertmanager rules for Harbor
ALERT_RULES="${ALERTMANAGER_RULES:-/etc/prometheus/rules/harbor.yml}"
mkdir -p "$(dirname "$ALERT_RULES")"
cat > "$ALERT_RULES" << 'EOF'
groups:
  - name: harbor
    rules:
      - alert: HarborDown
        expr: up{job="harbor"} == 0
        for: 2m
        labels:
          severity: critical
        annotations:
          summary: "Harbor registry is unreachable"

      - alert: HarborStorageHigh
        expr: harbor_storage_used_bytes / harbor_storage_total_bytes * 100 > 80
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Harbor storage utilization > 80%"

      - alert: HarborStorageCritical
        expr: harbor_storage_used_bytes / harbor_storage_total_bytes * 100 > 90
        for: 1m
        labels:
          severity: critical
        annotations:
          summary: "Harbor storage utilization > 90% — immediate action required"

      - alert: HarborReplicationFailed
        expr: harbor_replication_tasks_failed_total > 0
        for: 5m
        labels:
          severity: warning
        annotations:
          summary: "Harbor replication jobs are failing"

      - alert: HarborJobQueueHigh
        expr: harbor_task_queue_size > 1000
        for: 10m
        labels:
          severity: warning
        annotations:
          summary: "Harbor job queue is growing — check jobservice"
EOF

log "Alertmanager rules saved: $ALERT_RULES"

# Reload Prometheus if running
if systemctl is-active --quiet prometheus 2>/dev/null; then
  log "Reloading Prometheus..."
  systemctl reload prometheus 2>/dev/null || \
    curl -sX POST "http://localhost:9090/-/reload" 2>/dev/null || \
    warn "Could not reload Prometheus — restart manually"
fi

# Verify metrics endpoint
log "Verifying Harbor metrics endpoint..."
if curl -sk --max-time 5 "https://$HARBOR_HOST/metrics" 2>/dev/null | grep -q "^harbor_"; then
  echo -e "${GREEN}[PASS]${NC} Harbor metrics endpoint accessible"
else
  warn "Metrics endpoint not yet accessible — Harbor may need to be reconfigured and restarted"
  warn "Run: cd /opt/harbor && ./prepare && docker compose up -d"
fi

log "Setup complete. Monitor at Prometheus target: $HARBOR_HOST:$METRICS_PORT/metrics"
