#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

LOG_DIR="${LOG_DIR:-/var/log/docker-events}"
JOURNAL_TAG="${JOURNAL_TAG:-docker-net-events}"
DURATION="${DURATION:-}"  # empty = run forever, or e.g. "1h"
FILTER="${FILTER:-network}"  # "network", "container", or "" for all

log() { echo -e "${GREEN}[INFO]${NC} $1"; }

mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/events-$(date +%Y%m%d).log"

log "=== Docker Event Collector ==="
log "Filter: ${FILTER:-all events}"
log "Log: $LOG_FILE"
log "Journal tag: $JOURNAL_TAG"

# Build docker events command
EVENT_ARGS=(docker events --format '{{json .}}')
[ -n "$FILTER" ] && EVENT_ARGS+=(--filter "type=$FILTER")
[ -n "$DURATION" ] && EVENT_ARGS+=(--since "$(date -d "-$DURATION" -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)")

# Run in foreground, pipe to log and systemd journal
"${EVENT_ARGS[@]}" 2>/dev/null | while IFS= read -r event_json; do
  TIMESTAMP=$(echo "$event_json" | python3 -c "
import json,sys,datetime
d=json.load(sys.stdin)
ts=d.get('time',0)
print(datetime.datetime.fromtimestamp(ts,tz=datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
" 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)

  EVENT_TYPE=$(echo "$event_json" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('Type','?'))
" 2>/dev/null || echo "?")

  EVENT_ACTION=$(echo "$event_json" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('Action','?'))
" 2>/dev/null || echo "?")

  ACTOR=$(echo "$event_json" | python3 -c "
import json,sys
d=json.load(sys.stdin)
a=d.get('Actor',{})
attrs=a.get('Attributes',{})
name=attrs.get('name',a.get('ID','?')[:12])
print(name)
" 2>/dev/null || echo "?")

  LINE="$TIMESTAMP [$EVENT_TYPE/$EVENT_ACTION] $ACTOR | $event_json"

  # Append to file
  echo "$LINE" >> "$LOG_FILE"

  # Send to systemd journal
  if command -v systemd-cat &>/dev/null; then
    echo "$LINE" | systemd-cat -t "$JOURNAL_TAG" -p info
  fi

  # Print to stdout with color coding
  case "$EVENT_ACTION" in
    connect|create)    echo -e "${GREEN}[+]${NC} $TIMESTAMP [$EVENT_TYPE] $EVENT_ACTION $ACTOR" ;;
    disconnect|destroy) echo -e "${YELLOW}[-]${NC} $TIMESTAMP [$EVENT_TYPE] $EVENT_ACTION $ACTOR" ;;
    *)                 echo "$TIMESTAMP [$EVENT_TYPE/$EVENT_ACTION] $ACTOR" ;;
  esac
done

log "Event collection stopped"
log "Review events: journalctl -t $JOURNAL_TAG"
log "Log file: $LOG_FILE"
