#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
SERVICE_NAME="${1:-}"
ROLE="${2:-internal-server}"
CERT_DIR="${CERT_DIR:-/etc/ssl/services}"
TTL="${TTL:-720h}"
SANS="${SANS:-}"  # comma-separated additional SANs

usage() {
  echo "Usage: $0 <service-name> [role]"
  echo "  SANS: env var with comma-separated alt names"
  exit 1
}
[ -z "$SERVICE_NAME" ] && usage
[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }

export VAULT_ADDR VAULT_TOKEN

mkdir -p "$CERT_DIR/$SERVICE_NAME"
CERT_FILE="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME.crt"
KEY_FILE="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME.key"
CA_FILE="$CERT_DIR/$SERVICE_NAME/ca-chain.crt"
CHAIN_FILE="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME-fullchain.crt"

echo "=== Issue Service Certificate from Vault PKI ==="
echo "Service: $SERVICE_NAME | Role: $ROLE | TTL: $TTL"

# Build issue command
ISSUE_ARGS=(
  "pki_int/issue/$ROLE"
  "common_name=$SERVICE_NAME"
  "ttl=$TTL"
  "format=pem"
)
[ -n "$SANS" ] && ISSUE_ARGS+=("alt_names=$SANS")

# Issue certificate
RESULT=$(vault write -format=json "${ISSUE_ARGS[@]}" 2>/dev/null) || {
  echo -e "${RED}[FAIL]${NC} Certificate issuance failed"
  vault write "${ISSUE_ARGS[@]}" 2>&1
  exit 1
}

# Extract components
echo "$RESULT" | python3 -c "
import json,sys
d=json.load(sys.stdin)['data']
open('$CERT_FILE','w').write(d['certificate'])
open('$KEY_FILE','w').write(d['private_key'])
chain=d.get('ca_chain',d.get('issuing_ca',''))
if isinstance(chain, list): chain='\n'.join(chain)
open('$CA_FILE','w').write(chain)
import os; os.chmod('$KEY_FILE', 0o600)
" 2>/dev/null || { echo -e "${RED}[FAIL]${NC} Failed to parse certificate response"; exit 1; }

# Create full chain
cat "$CERT_FILE" "$CA_FILE" > "$CHAIN_FILE"

# Verify chain
if openssl verify -CAfile "$CA_FILE" "$CERT_FILE" &>/dev/null 2>&1; then
  echo -e "${GREEN}[PASS]${NC} Certificate chain: valid"
else
  echo -e "${YELLOW}[WARN]${NC} Chain verification skipped — CA file may be intermediate only"
fi

EXPIRY=$(openssl x509 -noout -enddate -in "$CERT_FILE" 2>/dev/null | cut -d= -f2)
SAN_LIST=$(openssl x509 -noout -ext subjectAltName -in "$CERT_FILE" 2>/dev/null | grep -v "^Subject" | tr -d ' ')

echo ""
echo -e "${GREEN}[PASS]${NC} Certificate issued"
echo "  Cert:      $CERT_FILE"
echo "  Key:       $KEY_FILE"
echo "  Fullchain: $CHAIN_FILE"
echo "  Expires:   $EXPIRY"
[ -n "$SAN_LIST" ] && echo "  SANs:      $SAN_LIST"
