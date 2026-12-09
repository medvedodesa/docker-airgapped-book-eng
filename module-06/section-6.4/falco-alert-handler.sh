#!/usr/bin/env bash
# Falco alert handler — reads JSON alerts from stdin, forwards to Alertmanager and Loki
set -euo pipefail

ALERTMANAGER_URL="${ALERTMANAGER_URL:-http://alertmanager.internal:9093}"
LOKI_URL="${LOKI_URL:-http://loki.internal:3100}"
LOG_FILE="${LOG_FILE:-/var/log/falco-handler.log}"
RATE_LIMIT_WINDOW="${RATE_LIMIT_WINDOW:-60}"  # seconds
MAX_ALERTS_PER_WINDOW="${MAX_ALERTS_PER_WINDOW:-100}"

# Rate limiting state file
RATE_FILE="/tmp/falco-handler-rate-$$"
trap 'rm -f "$RATE_FILE"' EXIT
declare -A RATE_COUNTS=()
WINDOW_START=$(date +%s)

send_alertmanager() {
  local rule="$1" priority="$2" output="$3" hostname="$4" timestamp="$5"

  local severity="warning"
  [ "$priority" = "Critical" ] && severity="critical"
  [ "$priority" = "Emergency" ] && severity="critical"

  local payload
  payload=$(cat << EOF
[{
  "labels": {
    "alertname": "FalcoAlert",
    "rule": "${rule//\"/\'}",
    "priority": "$priority",
    "severity": "$severity",
    "host": "$hostname",
    "source": "falco"
  },
  "annotations": {
    "summary": "${rule//\"/\'}",
    "description": "${output:0:500}",
    "timestamp": "$timestamp"
  },
  "startsAt": "$timestamp",
  "generatorURL": "http://$hostname/falco"
}]
EOF
)
  curl -s -X POST "$ALERTMANAGER_URL/api/v1/alerts" \
    -H "Content-Type: application/json" \
    -d "$payload" \
    --max-time 5 2>/dev/null || true
}

send_loki() {
  local rule="$1" priority="$2" output="$3" hostname="$4" timestamp_ns="$5"

  local payload
  payload=$(cat << EOF
{
  "streams": [{
    "stream": {
      "job": "falco",
      "host": "$hostname",
      "rule": "${rule//\"/\'}",
      "priority": "$priority"
    },
    "values": [["$timestamp_ns", "${output//\"/\\'}"]]
  }]
}
EOF
)
  curl -s -X POST "$LOKI_URL/loki/api/v1/push" \
    -H "Content-Type: application/json" \
    -d "$payload" \
    --max-time 5 2>/dev/null || true
}

rate_check() {
  local rule="$1"
  local NOW; NOW=$(date +%s)
  local window_key; window_key=$(( NOW / RATE_LIMIT_WINDOW ))

  # Reset counts if window has passed
  if (( NOW - WINDOW_START > RATE_LIMIT_WINDOW )); then
    declare -g -A RATE_COUNTS=()
    declare -g WINDOW_START=$NOW
  fi

  local count="${RATE_COUNTS[$rule]:-0}"
  if (( count >= MAX_ALERTS_PER_WINDOW )); then
    return 1  # Rate limited
  fi
  RATE_COUNTS["$rule"]=$(( count + 1 ))
  return 0
}

# Process alerts from stdin (Falco pipes to this script)
while IFS= read -r line; do
  [ -z "$line" ] && continue

  # Parse JSON alert
  ALERT_DATA=$(echo "$line" | python3 -c "
import json, sys
try:
    d = json.loads(sys.stdin.read())
    rule = d.get('rule', 'unknown')
    priority = d.get('priority', 'Notice')
    output = d.get('output', '')
    hostname = d.get('hostname', 'unknown')
    time = d.get('time', '')
    print(f'{rule}|{priority}|{output}|{hostname}|{time}')
except Exception as e:
    print(f'parse_error|Notice|{sys.stdin.read()[:200]}|unknown|')
" 2>/dev/null || echo "parse_error|Notice|$line|unknown|")

  IFS='|' read -r RULE PRIORITY OUTPUT HOSTNAME TIMESTAMP <<< "$ALERT_DATA"

  # Log the alert
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) FALCO [$PRIORITY] $RULE: ${OUTPUT:0:200}" >> "$LOG_FILE" 2>/dev/null || true

  # Rate limiting per rule
  if ! rate_check "$RULE"; then
    echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) RATE_LIMITED $RULE" >> "$LOG_FILE" 2>/dev/null || true
    continue
  fi

  # Timestamp for Loki (nanoseconds)
  TIMESTAMP_NS=$(date -d "${TIMESTAMP:-now}" +%s%N 2>/dev/null || date +%s%N)

  # Forward to Alertmanager
  send_alertmanager "$RULE" "$PRIORITY" "$OUTPUT" "$HOSTNAME" "${TIMESTAMP:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"

  # Forward to Loki
  send_loki "$RULE" "$PRIORITY" "$OUTPUT" "$HOSTNAME" "$TIMESTAMP_NS"

done
