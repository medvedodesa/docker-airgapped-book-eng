#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
SECRET_PATH="${1:-}"
SECRET_KEY="${2:-password}"
NEW_VALUE="${3:-}"
CONSUMERS="${CONSUMERS:-}"  # comma-separated consumer services to verify

usage() {
  echo "Usage: $0 <secret-path> <key> <new-value>"
  echo "  CONSUMERS: comma-separated services to restart/verify after rotation"
  exit 1
}
[ -z "$SECRET_PATH" ] && usage
[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }

export VAULT_ADDR VAULT_TOKEN

echo "=== Static Secret Rotation ==="
echo "Path: $SECRET_PATH | Key: $SECRET_KEY"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Step 1: Read current version for rollback
CURRENT=$(vault kv get -format=json "$SECRET_PATH" 2>/dev/null || echo "{}")
CURRENT_VERSION=$(echo "$CURRENT" | python3 -c "
import json,sys; d=json.load(sys.stdin)
print(d.get('data',{}).get('metadata',{}).get('version',0))
" 2>/dev/null || echo "0")
echo -e "${GREEN}[INFO]${NC} Current version: $CURRENT_VERSION"

# Generate new value if not provided
if [ -z "$NEW_VALUE" ]; then
  NEW_VALUE=$(openssl rand -base64 32 | tr -d '/+=' | head -c 32)
  echo -e "${YELLOW}[INFO]${NC} Generated new value (32 chars)"
fi

# Step 2: Write new secret
echo -e "${GREEN}[INFO]${NC} Writing new value..."
vault kv put "$SECRET_PATH" "$SECRET_KEY=$NEW_VALUE" 2>/dev/null

NEW_VERSION=$(vault kv get -format=json "$SECRET_PATH" 2>/dev/null | python3 -c "
import json,sys; d=json.load(sys.stdin)
print(d.get('data',{}).get('metadata',{}).get('version',0))
" 2>/dev/null || echo "0")
echo -e "${GREEN}[PASS]${NC} New version: $NEW_VERSION"

# Step 3: Notify and verify consumers
if [ -n "$CONSUMERS" ]; then
  echo ""
  echo "--- Consumer Verification ---"
  IFS=',' read -ra CONSUMER_LIST <<< "$CONSUMERS"
  FAILED_CONSUMERS=()

  for service in "${CONSUMER_LIST[@]}"; do
    service="${service// /}"
    echo -e "${GREEN}[INFO]${NC} Checking consumer: $service"

    # Try to reload the service
    if systemctl reload "$service" &>/dev/null 2>&1; then
      sleep 3
      if systemctl is-active --quiet "$service" 2>/dev/null; then
        echo -e "${GREEN}[PASS]${NC}   $service: reloaded and healthy"
      else
        echo -e "${RED}[FAIL]${NC}   $service: unhealthy after reload"
        FAILED_CONSUMERS+=("$service")
      fi
    elif docker restart "$service" &>/dev/null 2>&1; then
      sleep 5
      if docker inspect "$service" --format '{{.State.Status}}' 2>/dev/null | grep -q "running"; then
        echo -e "${GREEN}[PASS]${NC}   $service (container): restarted and running"
      else
        echo -e "${RED}[FAIL]${NC}   $service (container): not running after restart"
        FAILED_CONSUMERS+=("$service")
      fi
    else
      echo -e "${YELLOW}[WARN]${NC}   $service: cannot auto-reload — manual restart required"
    fi
  done

  # Rollback if consumers failed
  if [ "${#FAILED_CONSUMERS[@]}" -gt 0 ]; then
    echo ""
    echo -e "${RED}[FAIL]${NC} Consumers failed: ${FAILED_CONSUMERS[*]}"
    echo -e "${YELLOW}[INFO]${NC} Rolling back to version $CURRENT_VERSION..."
    OLD_VALUE=$(echo "$CURRENT" | python3 -c "
import json,sys; d=json.load(sys.stdin)
print(d.get('data',{}).get('data',{}).get('$SECRET_KEY',''))
" 2>/dev/null || echo "")
    if [ -n "$OLD_VALUE" ]; then
      vault kv put "$SECRET_PATH" "$SECRET_KEY=$OLD_VALUE" 2>/dev/null
      echo -e "${GREEN}[PASS]${NC} Rolled back to previous value"
    fi
    exit 1
  fi
fi

echo ""
echo -e "${GREEN}[PASS]${NC} Secret rotated: $SECRET_PATH v$CURRENT_VERSION → v$NEW_VERSION"
echo "Log: $(date -u +%Y-%m-%dT%H:%M:%SZ) ROTATED $SECRET_PATH $SECRET_KEY v$CURRENT_VERSION→$NEW_VERSION" \
  >> /var/log/vault-rotations.log 2>/dev/null || true
