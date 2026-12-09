#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

CONFIG_REPO="${CONFIG_REPO:-/opt/monitoring-config}"
GRAFANA_PROVISIONING="${CONFIG_REPO}/grafana/provisioning"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus:9090}"
LOKI_URL="${LOKI_URL:-http://loki:3100}"
GRAFANA_URL="${GRAFANA_URL:-http://grafana.internal:3000}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-admin}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }

log "=== Grafana Provisioning Configuration ==="
log "Config repo: $CONFIG_REPO"

# Create provisioning directory structure
for dir in \
  "$GRAFANA_PROVISIONING/datasources" \
  "$GRAFANA_PROVISIONING/dashboards" \
  "$GRAFANA_PROVISIONING/alerting" \
  "$GRAFANA_PROVISIONING/plugins" \
  "$CONFIG_REPO/grafana/dashboards/infrastructure" \
  "$CONFIG_REPO/grafana/dashboards/security" \
  "$CONFIG_REPO/grafana/dashboards/services"; do
  mkdir -p "$dir"
done

log "Provisioning directories created"

# Datasources
cat > "$GRAFANA_PROVISIONING/datasources/datasources.yml" << EOF
apiVersion: 1
datasources:
  - name: Prometheus
    type: prometheus
    access: proxy
    url: $PROMETHEUS_URL
    isDefault: true
    editable: false
    jsonData:
      timeInterval: "15s"
      queryTimeout: "60s"
      httpMethod: POST

  - name: Loki
    type: loki
    access: proxy
    url: $LOKI_URL
    editable: false
    jsonData:
      maxLines: 1000
      timeout: 60
EOF
echo -e "$PASS Datasource config: Prometheus + Loki"

# Dashboard providers
cat > "$GRAFANA_PROVISIONING/dashboards/dashboards.yml" << 'EOF'
apiVersion: 1
providers:
  - name: Infrastructure
    orgId: 1
    folder: Infrastructure
    type: file
    disableDeletion: true
    updateIntervalSeconds: 60
    allowUiUpdates: false
    options:
      path: /etc/grafana/dashboards/infrastructure

  - name: Security
    orgId: 1
    folder: Security
    type: file
    disableDeletion: true
    updateIntervalSeconds: 60
    allowUiUpdates: false
    options:
      path: /etc/grafana/dashboards/security

  - name: Services
    orgId: 1
    folder: Services
    type: file
    disableDeletion: true
    updateIntervalSeconds: 60
    allowUiUpdates: false
    options:
      path: /etc/grafana/dashboards/services
EOF
echo -e "$PASS Dashboard provider config: Infrastructure, Security, Services"

# Infrastructure dashboard
cat > "$CONFIG_REPO/grafana/dashboards/infrastructure/nodes.json" << 'DASHBOARD'
{
  "title": "Infrastructure — Node Overview",
  "uid": "infra-nodes-01",
  "tags": ["infrastructure", "nodes"],
  "refresh": "30s",
  "panels": [
    {
      "title": "CPU Usage %",
      "type": "graph",
      "targets": [{"expr": "100 - (avg by(hostname)(rate(node_cpu_seconds_total{mode=\"idle\"}[5m])) * 100)", "legendFormat": "{{hostname}}"}]
    },
    {
      "title": "Memory Available",
      "type": "graph",
      "targets": [{"expr": "node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes * 100", "legendFormat": "{{hostname}}"}]
    },
    {
      "title": "Disk Usage %",
      "type": "graph",
      "targets": [{"expr": "node_filesystem_used_bytes{mountpoint=\"/\"} / node_filesystem_size_bytes{mountpoint=\"/\"} * 100", "legendFormat": "{{hostname}} /"}]
    },
    {
      "title": "Disk Projection (30d)",
      "type": "stat",
      "targets": [{"expr": "predict_linear(node_filesystem_avail_bytes{mountpoint=\"/\"}[7d], 30*24*3600)", "legendFormat": "{{hostname}}"}]
    }
  ],
  "schemaVersion": 38
}
DASHBOARD

# Security dashboard
cat > "$CONFIG_REPO/grafana/dashboards/security/security-overview.json" << 'DASHBOARD'
{
  "title": "Security — Audit Overview",
  "uid": "security-audit-01",
  "tags": ["security", "audit", "compliance"],
  "refresh": "60s",
  "panels": [
    {
      "title": "Vault Operations (24h)",
      "type": "stat",
      "targets": [{"expr": "increase(vault_core_handle_request_count_total[24h])", "legendFormat": "requests"}]
    },
    {
      "title": "Harbor Pulls (24h)",
      "type": "graph",
      "targets": [{"expr": "increase(harbor_project_artifact_total[24h])", "legendFormat": "{{project}}"}]
    },
    {
      "title": "Falco Alerts",
      "type": "stat",
      "targets": [{"expr": "increase(falco_events_total{priority=~\"Critical|Emergency\"}[1h])", "legendFormat": "critical alerts"}]
    },
    {
      "title": "Vault Audit Log Events",
      "type": "logs",
      "targets": [{"expr": "{job=\"vault\"} |= \"audit\"", "legendFormat": ""}]
    }
  ],
  "schemaVersion": 38
}
DASHBOARD

# Apply provisioning to running Grafana (if accessible)
log ""
log "Applying provisioning to Grafana..."
GRAFANA_HTTP=$(curl -sk -u "admin:$GRAFANA_ADMIN_PASSWORD" \
  -o /dev/null -w "%{http_code}" "$GRAFANA_URL/api/health" 2>/dev/null || echo "000")

if [[ "$GRAFANA_HTTP" =~ ^2 ]]; then
  echo -e "$PASS Grafana reachable ($GRAFANA_HTTP)"
  # Reload provisioning
  curl -sk -u "admin:$GRAFANA_ADMIN_PASSWORD" \
    -X POST "$GRAFANA_URL/api/admin/provisioning/dashboards/reload" &>/dev/null && \
    echo -e "$PASS Dashboards reloaded from provisioning"
  curl -sk -u "admin:$GRAFANA_ADMIN_PASSWORD" \
    -X POST "$GRAFANA_URL/api/admin/provisioning/datasources/reload" &>/dev/null && \
    echo -e "$PASS Datasources reloaded from provisioning"
else
  echo -e "${YELLOW}[WARN]${NC} Grafana not reachable at $GRAFANA_URL — provisioning will apply on next container start"
fi

echo ""
echo -e "$PASS Provisioning setup complete"
echo "  Datasources:  $GRAFANA_PROVISIONING/datasources/"
echo "  Dashboards:   $GRAFANA_PROVISIONING/dashboards/"
echo "  JSON files:   $CONFIG_REPO/grafana/dashboards/"
echo ""
echo "Test: destroy and recreate Grafana container — all dashboards should reappear automatically"
