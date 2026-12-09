#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

AGENT_SOCK="${SPIRE_AGENT_SOCK:-/tmp/spire-agent/public/api.sock}"
MIN_TTL="${MIN_TTL:-300}"
WARN_TTL="${WARN_TTL:-600}"
FINDINGS=0

echo "=== SVID Verification ==="
echo "Agent socket: $AGENT_SOCK"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

command -v spire-agent &>/dev/null || { echo -e "$FAIL spire-agent CLI not found"; exit 1; }
[ -S "$AGENT_SOCK" ] || { echo -e "$FAIL SPIRE Agent socket not found: $AGENT_SOCK"; exit 1; }

# Fetch SVIDs
SVID_OUTPUT=$(spire-agent api fetch svid -socketPath "$AGENT_SOCK" 2>/dev/null || echo "")

if [ -z "$SVID_OUTPUT" ]; then
  echo -e "$FAIL No SVIDs returned — agent may not have any registered workloads"
  exit 1
fi

NOW_EPOCH=$(date +%s)

# Parse SVID output
SVID_COUNT=0
echo "$SVID_OUTPUT" | while IFS= read -r line; do
  if echo "$line" | grep -q "SPIFFE ID"; then
    SPIFFE_ID=$(echo "$line" | awk '{print $NF}')
    echo ""
    echo "SVID: $SPIFFE_ID"
  fi

  if echo "$line" | grep -q "Expiry\|Expires\|expires"; then
    EXPIRY_STR=$(echo "$line" | sed 's/.*Expiry[: ]*//' | tr -d '"' | xargs)
    if [ -n "$EXPIRY_STR" ]; then
      EXPIRY_EPOCH=$(date -d "$EXPIRY_STR" +%s 2>/dev/null || \
                    date -j -f "%Y-%m-%dT%H:%M:%S" "${EXPIRY_STR%%Z*}" +%s 2>/dev/null || \
                    echo "0")
      TTL=$(( EXPIRY_EPOCH - NOW_EPOCH ))

      if [ "$TTL" -le 0 ]; then
        echo -e "$FAIL SVID EXPIRED at $EXPIRY_STR"
      elif [ "$TTL" -lt "$MIN_TTL" ]; then
        echo -e "$FAIL TTL ${TTL}s — below minimum ${MIN_TTL}s threshold"
        echo -e "       SVID should have been rotated before reaching this TTL"
      elif [ "$TTL" -lt "$WARN_TTL" ]; then
        echo -e "$WARN TTL ${TTL}s — below ${WARN_TTL}s threshold (rotation imminent)"
      else
        echo -e "$PASS TTL ${TTL}s — valid"
      fi
      echo "  Expiry: $EXPIRY_STR"
    fi
  fi

  if echo "$line" | grep -q "Subject"; then
    echo "  Subject: $(echo "$line" | sed 's/.*Subject[: ]*//')"
  fi
done

# Count SVIDs
SVID_COUNT=$(echo "$SVID_OUTPUT" | grep -c "SPIFFE ID" || echo "0")
echo ""
echo "Total SVIDs: $SVID_COUNT"
echo ""

if [ "$SVID_COUNT" -gt 0 ]; then
  echo -e "$PASS SPIRE Agent has $SVID_COUNT active SVID(s)"
else
  echo -e "$FAIL No valid SVIDs found"
  exit 1
fi
