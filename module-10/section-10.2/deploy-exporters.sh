#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HOSTS_FILE="${HOSTS_FILE:-./infrastructure-hosts.txt}"
PROMETHEUS_CONFIG_DIR="${PROMETHEUS_CONFIG_DIR:-/opt/monitoring-config/prometheus/targets}"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus.internal:9090}"
SSH_USER="${SSH_USER:-root}"
NODE_EXPORTER_PORT="${NODE_EXPORTER_PORT:-9100}"
CADVISOR_PORT="${CADVISOR_PORT:-8080}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }

log "=== Deploy Prometheus Exporters ==="
log "Target hosts: ${HOSTS_FILE}"
log "Harbor: $HARBOR_HOST"
echo ""

mkdir -p "$PROMETHEUS_CONFIG_DIR/nodes" "$PROMETHEUS_CONFIG_DIR/docker"

# Create hosts file if not present
if [ ! -f "$HOSTS_FILE" ]; then
  cat > "$HOSTS_FILE" << 'EOF'
# Infrastructure host inventory
# Format: hostname_or_ip  labels (key=value,key=value)
# localhost  role=monitoring,env=production
EOF
  log "Created template: $HOSTS_FILE — add your hosts and re-run"
  exit 0
fi

DEPLOYED=0; FAILED=0

while IFS=' ' read -r host labels; do
  [[ "$host" =~ ^#.*$ ]] || [ -z "$host" ] && continue
  log "Deploying to: $host ($labels)"

  # Deploy node_exporter
  SSH_CMD="ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=no $SSH_USER@$host"

  DEPLOY_RESULT=$($SSH_CMD bash << REMOTE
set -e
# Pull from Harbor
docker pull $HARBOR_HOST/monitoring/prom/node-exporter:v1.7.0 2>/dev/null || exit 1

# Stop existing
docker rm -f node-exporter 2>/dev/null || true

# Start node_exporter
docker run -d \\
  --name node-exporter \\
  --restart unless-stopped \\
  --net="host" \\
  --pid="host" \\
  -v "/:/host:ro,rslave" \\
  $HARBOR_HOST/monitoring/prom/node-exporter:v1.7.0 \\
  --path.rootfs=/host \\
  --web.listen-address=":$NODE_EXPORTER_PORT"

# Deploy cAdvisor
docker pull $HARBOR_HOST/monitoring/gcr.io/cadvisor/cadvisor:v0.49.1 2>/dev/null || true
docker rm -f cadvisor 2>/dev/null || true
docker run -d \\
  --name cadvisor \\
  --restart unless-stopped \\
  --privileged \\
  -p $CADVISOR_PORT:8080 \\
  -v /:/rootfs:ro \\
  -v /var/run:/var/run:ro \\
  -v /sys:/sys:ro \\
  -v /var/lib/docker/:/var/lib/docker:ro \\
  $HARBOR_HOST/monitoring/gcr.io/cadvisor/cadvisor:v0.49.1

echo "DEPLOYED"
REMOTE
  2>/dev/null || echo "FAILED")

  if echo "$DEPLOY_RESULT" | grep -q "DEPLOYED"; then
    echo -e "$PASS $host: node_exporter + cAdvisor deployed"
    ((DEPLOYED++))

    # Add to Prometheus target config
    LABELS_YAML=""
    IFS=',' read -ra LABEL_PAIRS <<< "${labels:-}"
    for pair in "${LABEL_PAIRS[@]}"; do
      k="${pair%%=*}"; v="${pair##*=}"
      LABELS_YAML+="      ${k}: '${v}'\n"
    done

    # Node exporter target file
    cat > "$PROMETHEUS_CONFIG_DIR/nodes/${host}.yml" << EOF
- targets:
    - '${host}:${NODE_EXPORTER_PORT}'
  labels:
    hostname: '${host}'
$(printf "$LABELS_YAML")
EOF

    # cAdvisor target file
    cat > "$PROMETHEUS_CONFIG_DIR/docker/${host}.yml" << EOF
- targets:
    - '${host}:${CADVISOR_PORT}'
  labels:
    hostname: '${host}'
    job: 'cadvisor'
$(printf "$LABELS_YAML")
EOF
  else
    echo -e "$FAIL $host: deployment failed"
    ((FAILED++))
  fi
done < "$HOSTS_FILE"

# Hot-reload Prometheus
log ""
log "Reloading Prometheus configuration..."
RELOAD_CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$PROMETHEUS_URL/-/reload" 2>/dev/null || echo "000")
if [ "$RELOAD_CODE" = "200" ]; then
  echo -e "$PASS Prometheus hot-reload: OK"
else
  echo -e "$WARN Prometheus hot-reload returned HTTP $RELOAD_CODE — restart if needed"
fi

# Verify targets are UP
sleep 5
TARGET_COUNT=$(curl -s "$PROMETHEUS_URL/api/v1/targets" 2>/dev/null | \
  python3 -c "
import json,sys
d=json.load(sys.stdin)
active=[t for t in d.get('data',{}).get('activeTargets',[]) if t.get('health')=='up']
print(len(active))
" 2>/dev/null || echo "?")

log ""
log "=== Deployment Summary ==="
log "Deployed: $DEPLOYED | Failed: $FAILED"
log "Prometheus active targets UP: $TARGET_COUNT"
log "Verify: $PROMETHEUS_URL/targets"
[ "$FAILED" -gt 0 ] && exit 1 || exit 0
