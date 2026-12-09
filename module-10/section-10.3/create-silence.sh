#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

ALERTMANAGER_URL="${ALERTMANAGER_URL:-http://alertmanager.internal:9093}"
COMMENT="${COMMENT:-Maintenance silence}"
DURATION="${DURATION:-2h}"
CREATED_BY="${CREATED_BY:-$(whoami)@$(hostname)}"
MATCHERS="${1:-}"  # e.g. "alertname=NodeDown,hostname=host1"
DRY_RUN="${DRY_RUN:-false}"

usage() {
  cat << EOF
Usage: $0 <matchers>

  matchers: comma-separated label=value pairs, e.g.:
    "alertname=NodeDown"
    "alertname=NodeDown,severity=warning"
    "hostname=host1.internal"

  Environment variables:
    ALERTMANAGER_URL  (default: http://alertmanager.internal:9093)
    DURATION          silence duration, e.g. 30m, 2h, 1d (default: 2h)
    COMMENT           reason for silence (default: Maintenance silence)
    DRY_RUN           if "true", print payload without posting (default: false)
EOF
  exit 1
}

[ -z "$MATCHERS" ] && usage

echo "=== Alertmanager Silence Creation ==="
echo "Alertmanager: $ALERTMANAGER_URL"
echo "Duration: $DURATION | By: $CREATED_BY"
echo "Matchers: $MATCHERS"
echo ""

# Parse duration into ISO 8601 end time
parse_duration_seconds() {
  local dur="$1"
  local unit="${dur: -1}"
  local val="${dur:0:-1}"
  case "$unit" in
    m) echo $(( val * 60 )) ;;
    h) echo $(( val * 3600 )) ;;
    d) echo $(( val * 86400 )) ;;
    *) echo $(( dur )) ;;  # assume seconds
  esac
}

NOW_EPOCH=$(date +%s)
DUR_SECS=$(parse_duration_seconds "$DURATION")
END_EPOCH=$(( NOW_EPOCH + DUR_SECS ))
START_TIME=$(date -u +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)
END_TIME=$(date -u -d "@$END_EPOCH" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || \
           date -u -r "$END_EPOCH" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || \
           date -u +%Y-%m-%dT%H:%M:%SZ)

# Build matchers JSON array
MATCHERS_JSON=$(python3 << PYEOF
matchers_str = "$MATCHERS"
import json

matchers = []
for pair in matchers_str.split(','):
    pair = pair.strip()
    if '=~' in pair:
        k, v = pair.split('=~', 1)
        matchers.append({"name": k, "value": v, "isRegex": True})
    elif '!=' in pair:
        k, v = pair.split('!=', 1)
        matchers.append({"name": k, "value": v, "isRegex": False, "isEqual": False})
    elif '=' in pair:
        k, v = pair.split('=', 1)
        matchers.append({"name": k, "value": v, "isRegex": False})

print(json.dumps(matchers))
PYEOF
)

PAYLOAD=$(python3 -c "
import json
payload = {
    'matchers': $MATCHERS_JSON,
    'startsAt': '$START_TIME',
    'endsAt': '$END_TIME',
    'createdBy': '$CREATED_BY',
    'comment': '$COMMENT'
}
print(json.dumps(payload, indent=2))
")

echo "Payload:"
echo "$PAYLOAD"
echo ""

if [ "$DRY_RUN" = "true" ]; then
  echo -e "${YELLOW}[DRY-RUN]${NC} Would POST to $ALERTMANAGER_URL/api/v2/silences"
  exit 0
fi

# Create silence
RESPONSE=$(curl -s -X POST \
  -H "Content-Type: application/json" \
  -d "$PAYLOAD" \
  "$ALERTMANAGER_URL/api/v2/silences" 2>/dev/null || echo "{}")

SILENCE_ID=$(echo "$RESPONSE" | python3 -c "
import json, sys
d = json.load(sys.stdin)
print(d.get('silenceID', d.get('id', '')))
" 2>/dev/null || echo "")

if [ -n "$SILENCE_ID" ]; then
  echo -e "$PASS Silence created: $SILENCE_ID"
  echo "  Expires: $END_TIME ($DURATION)"
  echo ""
  echo "View:   $ALERTMANAGER_URL/#/silences"
  echo "Delete: curl -X DELETE $ALERTMANAGER_URL/api/v2/silence/$SILENCE_ID"

  # Log to audit trail
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) SILENCE_CREATED id=$SILENCE_ID matchers=$MATCHERS duration=$DURATION by=$CREATED_BY comment='$COMMENT'" \
    >> /var/log/alertmanager-silences.log 2>/dev/null || true
else
  echo -e "$FAIL Failed to create silence"
  echo "Response: $RESPONSE"
  exit 1
fi
