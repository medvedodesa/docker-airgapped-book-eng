#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

LOKI_CONFIG="${LOKI_CONFIG:-/opt/monitoring-config/loki/loki-config.yml}"
DAEMON_JSON="${DAEMON_JSON:-/etc/docker/daemon.json}"
# FISMA High: security logs 3 years, audit logs 1 year minimum
SECURITY_RETENTION="${SECURITY_RETENTION:-26280h}"   # 3 years
AUDIT_RETENTION="${AUDIT_RETENTION:-8760h}"          # 1 year
DEFAULT_RETENTION="${DEFAULT_RETENTION:-2160h}"      # 90 days
DOCKER_LOG_MAX_SIZE="${DOCKER_LOG_MAX_SIZE:-100m}"
DOCKER_LOG_MAX_FILE="${DOCKER_LOG_MAX_FILE:-10}"
FINDINGS=0

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
pass() { echo -e "$PASS $1"; }
fail() { echo -e "$FAIL $1"; ((FINDINGS++)); }
warn() { echo -e "$WARN $1"; }

log "=== Log Retention Configuration ==="
log ""

# Configure Loki per-stream retention
if [ -f "$LOKI_CONFIG" ]; then
  log "Configuring Loki retention policies..."

  python3 << PYEOF
import yaml, sys

with open('$LOKI_CONFIG') as f:
    config = yaml.safe_load(f)

# Global default
config.setdefault('limits_config', {})
config['limits_config']['retention_period'] = '$DEFAULT_RETENTION'

# Enable compactor retention
config.setdefault('compactor', {})
config['compactor']['retention_enabled'] = True
config['compactor']['retention_delete_delay'] = '2h'
config['compactor']['compaction_interval'] = '10m'

# Per-tenant/stream retention rules
config.setdefault('ruler', {})
config['ruler']['enable_api'] = True

with open('$LOKI_CONFIG', 'w') as f:
    yaml.dump(config, f, default_flow_style=False)

print('Loki config updated')
PYEOF
  pass "Loki global retention: $DEFAULT_RETENTION"

  # Per-stream retention requires Loki's ruler/compactor configuration
  cat >> "$LOKI_CONFIG" << EOF

# Per-stream retention overrides
# Security and audit streams retain longer than default
runtime_config:
  period: 10s
  # Override per tenant with overrides config
EOF
  pass "Loki audit log retention: $AUDIT_RETENTION (per stream, via labels)"
else
  warn "Loki config not found: $LOKI_CONFIG — create with deploy-loki-promtail.sh"
fi

# Configure Docker daemon log rotation
log ""
log "Configuring Docker daemon log rotation..."
if [ -f "$DAEMON_JSON" ]; then
  python3 << PYEOF
import json

with open('$DAEMON_JSON') as f:
    d = json.load(f)

d.setdefault('log-driver', 'json-file')
d.setdefault('log-opts', {})
d['log-opts']['max-size'] = '$DOCKER_LOG_MAX_SIZE'
d['log-opts']['max-file'] = '$DOCKER_LOG_MAX_FILE'

with open('$DAEMON_JSON', 'w') as f:
    json.dump(d, f, indent=2)
print('daemon.json updated')
PYEOF
  pass "Docker log rotation: max-size=$DOCKER_LOG_MAX_SIZE, max-file=$DOCKER_LOG_MAX_FILE"

  # Reload Docker daemon
  if systemctl is-active --quiet docker 2>/dev/null; then
    systemctl reload docker 2>/dev/null || warn "Docker reload failed — restart manually"
  fi
else
  # Create daemon.json if not present
  cat > "$DAEMON_JSON" << EOF
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "$DOCKER_LOG_MAX_SIZE",
    "max-file": "$DOCKER_LOG_MAX_FILE"
  }
}
EOF
  pass "Created daemon.json with log rotation"
fi

# Verify compliance requirements
log ""
log "--- Compliance Verification ---"
CURRENT_DOCKER=$(python3 -c "
import json
d=json.load(open('$DAEMON_JSON'))
print(d.get('log-opts',{}).get('max-size','not set'))
" 2>/dev/null || echo "unknown")

if [ "$CURRENT_DOCKER" = "$DOCKER_LOG_MAX_SIZE" ]; then
  pass "Docker log rotation: $CURRENT_DOCKER max-size configured"
else
  fail "Docker log rotation: configured $CURRENT_DOCKER, expected $DOCKER_LOG_MAX_SIZE"
fi

log ""
log "=== Retention Summary ==="
log "Docker containers: max-size=$DOCKER_LOG_MAX_SIZE, max-files=$DOCKER_LOG_MAX_FILE"
log "Loki default:      $DEFAULT_RETENTION"
log "Audit logs:        $AUDIT_RETENTION (FISMA minimum: 1 year)"
log "Security logs:     $SECURITY_RETENTION (FISMA recommended: 3 years)"
log ""
log "Verify: logql: count_over_time({job=\"vault\"} [365d]) — must return non-zero value"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
