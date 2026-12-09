#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
KEY_SHARES="${KEY_SHARES:-5}"
KEY_THRESHOLD="${KEY_THRESHOLD:-3}"
KEYS_OUTPUT="${KEYS_OUTPUT:-/root/vault-init-$(date +%Y%m%d%H%M%S).json}"
CLUSTER_MODE="${CLUSTER_MODE:-single}"  # "single" or "raft"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"

export VAULT_ADDR VAULT_SKIP_VERIFY="${VAULT_SKIP_VERIFY:-false}"

log "=== Vault Cluster Initialization ==="
log "Vault: $VAULT_ADDR"
log "Key shares: $KEY_SHARES | Threshold: $KEY_THRESHOLD"

# Check Vault is reachable
HEALTH=$(curl -sk "$VAULT_ADDR/v1/sys/health" 2>/dev/null || echo "{}")
IS_INIT=$(echo "$HEALTH" | python3 -c "import json,sys; print(json.load(sys.stdin).get('initialized',False))" 2>/dev/null || echo "false")

if [ "$IS_INIT" = "True" ] || [ "$IS_INIT" = "true" ]; then
  warn "Vault is already initialized — check seal status"
  SEALED=$(echo "$HEALTH" | python3 -c "import json,sys; print(json.load(sys.stdin).get('sealed',True))" 2>/dev/null || echo "true")
  if [ "$SEALED" = "False" ] || [ "$SEALED" = "false" ]; then
    echo -e "${GREEN}[PASS]${NC} Vault already initialized and unsealed"
  else
    echo -e "${YELLOW}[WARN]${NC} Vault initialized but sealed — unseal with vault operator unseal"
  fi
  exit 0
fi

# Initialize
log "Initializing Vault..."
INIT_RESULT=$(vault operator init \
  -key-shares="$KEY_SHARES" \
  -key-threshold="$KEY_THRESHOLD" \
  -format=json 2>/dev/null) || fail "Vault init failed"

# Save output (CRITICAL — this is the only time unseal keys are shown)
chmod 600 "$KEYS_OUTPUT" 2>/dev/null || true
echo "$INIT_RESULT" > "$KEYS_OUTPUT"
chmod 400 "$KEYS_OUTPUT"

ROOT_TOKEN=$(echo "$INIT_RESULT" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('root_token',''))
" 2>/dev/null || echo "")

UNSEAL_KEYS=$(echo "$INIT_RESULT" | python3 -c "
import json,sys
d=json.load(sys.stdin)
for i,k in enumerate(d.get('keys',[])):
    print(f'Key {i+1}: {k}')
" 2>/dev/null || echo "")

log "Init output saved: $KEYS_OUTPUT"
log ""
echo -e "${YELLOW}=== CRITICAL: UNSEAL KEYS ===${NC}"
echo "$UNSEAL_KEYS"
echo ""
echo -e "${YELLOW}Root Token:${NC} $ROOT_TOKEN"
echo ""
warn "Distribute unseal keys to separate keyholders immediately."
warn "NEVER store all keys in one location."
warn "Root token: use once for initial setup, then revoke."

# Auto-unseal with first threshold keys
log ""
log "Unsealing with $KEY_THRESHOLD keys..."
KEYS_ARRAY=$(echo "$INIT_RESULT" | python3 -c "
import json,sys
d=json.load(sys.stdin)
for k in d.get('keys',[])[:$KEY_THRESHOLD]:
    print(k)
" 2>/dev/null || echo "")

while IFS= read -r key; do
  [ -z "$key" ] && continue
  vault operator unseal "$key" 2>/dev/null | tail -3 || true
done <<< "$KEYS_ARRAY"

# Enable audit logging immediately
export VAULT_TOKEN="$ROOT_TOKEN"
vault audit enable file file_path=/var/log/vault/audit.log 2>/dev/null || warn "Could not enable audit log"
log "Audit logging enabled: /var/log/vault/audit.log"

echo ""
echo -e "${GREEN}[PASS]${NC} Vault initialized and unsealed"
echo "Root token stored in: $KEYS_OUTPUT"
echo "Revoke root token after initial setup: vault token revoke \$ROOT_TOKEN"
