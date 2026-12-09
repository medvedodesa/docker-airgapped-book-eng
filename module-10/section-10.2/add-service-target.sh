#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

SERVICE_NAME="${1:-}"
TARGET_ADDRESS="${2:-}"  # host:port
PROMETHEUS_CONFIG_DIR="${PROMETHEUS_CONFIG_DIR:-/opt/monitoring-config/prometheus/targets}"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus.internal:9090}"
METRICS_PATH="${METRICS_PATH:-/metrics}"
SCRAPE_INTERVAL="${SCRAPE_INTERVAL:-30s}"

usage() {
  echo "Usage: $0 <service-name> <host:port>"
  echo "  METRICS_PATH:     metrics endpoint path (default: /metrics)"
  echo "  SCRAPE_INTERVAL:  scrape interval (default: 30s)"
  exit 1
}
[ -z "$SERVICE_NAME" ] || [ -z "$TARGET_ADDRESS" ] && usage

echo "=== Add Prometheus Service Target ==="
echo "Service: $SERVICE_NAME | Target: $TARGET_ADDRESS"

# Determine target directory
TARGET_DIR="$PROMETHEUS_CONFIG_DIR/services"
mkdir -p "$TARGET_DIR"
TARGET_FILE="$TARGET_DIR/$SERVICE_NAME.yml"

# Check if target already exists
if [ -f "$TARGET_FILE" ]; then
  echo -e "${YELLOW}[INFO]${NC} Target file exists: $TARGET_FILE — updating"
fi

# Write target file
cat > "$TARGET_FILE" << EOF
# Target: $SERVICE_NAME
# Added: $(date -u +%Y-%m-%dT%H:%M:%SZ) by $(whoami)@$(hostname)
- targets:
    - '$TARGET_ADDRESS'
  labels:
    job: '$SERVICE_NAME'
    metrics_path: '$METRICS_PATH'
    scrape_interval: '$SCRAPE_INTERVAL'
EOF

echo -e "$PASS Target file written: $TARGET_FILE"

# Verify Prometheus can parse the new config
if command -v promtool &>/dev/null; then
  if promtool check config /opt/monitoring-config/prometheus/prometheus.yml &>/dev/null 2>&1; then
    echo -e "$PASS Prometheus config syntax: valid"
  else
    echo -e "${RED}[FAIL]${NC} Config validation failed — check prometheus.yml"
    rm -f "$TARGET_FILE"
    exit 1
  fi
fi

# Hot-reload Prometheus
echo ""
echo "Triggering Prometheus hot-reload..."
RELOAD_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
  -X POST "$PROMETHEUS_URL/-/reload" 2>/dev/null || echo "000")

if [ "$RELOAD_CODE" = "200" ]; then
  echo -e "$PASS Prometheus reloaded (no restart required)"
else
  echo -e "${YELLOW}[WARN]${NC} Hot-reload returned HTTP $RELOAD_CODE"
  echo "       Enable with --web.enable-lifecycle flag"
fi

# Verify new target appears
sleep 5
echo ""
echo "Verifying target availability..."
TARGET_STATUS=$(curl -s "$PROMETHEUS_URL/api/v1/targets" 2>/dev/null | python3 -c "
import json, sys
data = json.load(sys.stdin)
targets = data.get('data', {}).get('activeTargets', [])
for t in targets:
    labels = t.get('labels', {})
    if labels.get('job') == '$SERVICE_NAME' or '$SERVICE_NAME' in str(labels):
        print(t.get('health', 'unknown'))
        break
else:
    print('not_found')
" 2>/dev/null || echo "unknown")

case "$TARGET_STATUS" in
  "up")
    echo -e "$PASS $SERVICE_NAME: UP — metrics are being scraped"
    ;;
  "down")
    echo -e "${YELLOW}[WARN]${NC} $SERVICE_NAME: DOWN — target added but not reachable yet"
    echo "       Check that $TARGET_ADDRESS exposes metrics at $METRICS_PATH"
    ;;
  "not_found")
    echo -e "${YELLOW}[WARN]${NC} Target not yet visible — may need a full Prometheus restart"
    ;;
  *)
    echo -e "${YELLOW}[INFO]${NC} Status: $TARGET_STATUS"
    ;;
esac

echo ""
echo "Monitor: $PROMETHEUS_URL/targets (filter: $SERVICE_NAME)"
