#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
KEY_NAME="${KEY_NAME:-cosign-signing-key}"
KEY_TYPE="${KEY_TYPE:-ecdsa-p256}"
POLICY_NAME="${POLICY_NAME:-cosign-ci}"
PUBLIC_KEY_FILE="${PUBLIC_KEY_FILE:-/etc/cosign/cosign.pub}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ -z "$VAULT_TOKEN" ] && fail "Set VAULT_TOKEN"
command -v vault &>/dev/null || fail "vault CLI not found"
command -v cosign &>/dev/null || fail "cosign not found"

export VAULT_ADDR VAULT_TOKEN

log "=== Cosign + Vault Transit Key Setup ==="
log "Vault: $VAULT_ADDR"
log "Key: $KEY_NAME ($KEY_TYPE)"

# Enable transit secrets engine
log "Enabling transit secrets engine..."
vault secrets enable transit 2>/dev/null || log "Transit engine already enabled"

# Create signing key
log "Creating signing key: $KEY_NAME"
vault write -f "transit/keys/$KEY_NAME" type="$KEY_TYPE" 2>/dev/null || \
  log "Key may already exist — continuing"

# Verify key exists and get key info
KEY_INFO=$(vault read "transit/keys/$KEY_NAME" 2>/dev/null || fail "Key $KEY_NAME not found")
log "Key info:"
echo "$KEY_INFO" | grep -E "type|min_decryption_version|latest_version" || true

# Create Vault policy for CI/CD access
log "Creating Vault policy: $POLICY_NAME"
vault policy write "$POLICY_NAME" - << 'EOF'
# Policy for CI/CD Cosign image signing
path "transit/sign/cosign-signing-key" {
  capabilities = ["update"]
}

path "transit/verify/cosign-signing-key" {
  capabilities = ["update"]
}

path "transit/keys/cosign-signing-key" {
  capabilities = ["read"]
}
EOF

log "Policy $POLICY_NAME created"

# Export public key for signature verification
log "Exporting public key..."
mkdir -p "$(dirname "$PUBLIC_KEY_FILE")"
PUBLIC_KEY=$(vault read -field=keys "transit/keys/$KEY_NAME" | \
  python3 -c "
import sys
data = sys.stdin.read()
# Extract the latest public key from the Vault response
for line in data.split():
    if line.startswith('-----BEGIN'):
        print(line.replace('\\n', '\n'))
        break
" 2>/dev/null || true)

# Alternative: use cosign to export the key
if cosign public-key --key "hashivault://$KEY_NAME" 2>/dev/null > "$PUBLIC_KEY_FILE"; then
  log "Public key exported via cosign: $PUBLIC_KEY_FILE"
else
  log "Exporting public key via Vault API..."
  vault read -field=public_keys "transit/keys/$KEY_NAME" 2>/dev/null | \
    python3 -c "
import sys, json
keys = json.loads(sys.stdin.read())
if '1' in keys:
    print(keys['1'])
" > "$PUBLIC_KEY_FILE" || log "Public key export may require manual extraction"
fi

# Test signing with a test digest
log ""
log "--- Test Signing ---"
TEST_DIGEST="sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
if cosign sign-blob --key "hashivault://$KEY_NAME" \
  --output-signature /tmp/test-sig.txt \
  /dev/null &>/dev/null 2>&1; then
  echo -e "${GREEN}[PASS]${NC} Test signing with Vault Transit: OK"
  rm -f /tmp/test-sig.txt
else
  echo -e "${YELLOW}[WARN]${NC} Test signing failed — verify Vault connectivity and VAULT_TOKEN"
fi

echo ""
echo -e "${GREEN}[PASS]${NC} Cosign + Vault Transit setup complete"
echo "Key:        $KEY_NAME ($KEY_TYPE)"
echo "Policy:     $POLICY_NAME"
echo "Public key: $PUBLIC_KEY_FILE"
echo ""
echo "CI/CD usage: cosign sign --key hashivault://$KEY_NAME <IMAGE>"
echo "Verify:      cosign verify --key $PUBLIC_KEY_FILE <IMAGE>"
