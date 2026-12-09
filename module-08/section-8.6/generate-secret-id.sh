#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
ROLE_NAME="${1:-}"
DEST_FILE="${2:-}"  # optional: write Secret ID to this file, then delete

usage() { echo "Usage: $0 <role-name> [dest-file]"; exit 1; }
[ -z "$ROLE_NAME" ] && usage
[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Generate AppRole Secret ID ==="
echo "Role: $ROLE_NAME | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Generate Secret ID
SECRET_ID_RESULT=$(vault write -format=json -f "auth/approle/role/$ROLE_NAME/secret-id" 2>/dev/null || echo "{}")
SECRET_ID=$(echo "$SECRET_ID_RESULT" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('secret_id',''))
" 2>/dev/null || echo "")
SECRET_ID_ACCESSOR=$(echo "$SECRET_ID_RESULT" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('secret_id_accessor',''))
" 2>/dev/null || echo "")

[ -z "$SECRET_ID" ] && { echo -e "${RED}[FAIL]${NC} Failed to generate Secret ID"; exit 1; }

echo -e "${GREEN}[PASS]${NC} Secret ID generated (accessor: $SECRET_ID_ACCESSOR)"

if [ -n "$DEST_FILE" ]; then
  # Write to temp file with tight permissions, then consumer reads it once
  TEMP_FILE=$(mktemp)
  echo "$SECRET_ID" > "$TEMP_FILE"
  chmod 400 "$TEMP_FILE"

  # Move to destination
  mv "$TEMP_FILE" "$DEST_FILE"
  chmod 400 "$DEST_FILE"
  echo "  Written to: $DEST_FILE"
  echo ""
  echo -e "${YELLOW}[IMPORTANT]${NC} Consumer must read $DEST_FILE and delete it immediately."
  echo "  After reading: rm -f $DEST_FILE"
  echo "  If compromised: vault write auth/approle/role/$ROLE_NAME/secret-id-accessor/destroy secret_id_accessor=$SECRET_ID_ACCESSOR"
else
  echo ""
  echo -e "${YELLOW}[IMPORTANT]${NC} Copy Secret ID below and delete from terminal history:"
  echo "SECRET_ID: $SECRET_ID"
  echo ""
  echo -e "${YELLOW}[WARN]${NC} This Secret ID is shown once — store securely or write to a file"
  echo "  Revoke if compromised: vault write auth/approle/role/$ROLE_NAME/secret-id-accessor/destroy secret_id_accessor=$SECRET_ID_ACCESSOR"
fi

# Log generation event (without the actual Secret ID)
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) SECRET_ID_GENERATED role=$ROLE_NAME accessor=$SECRET_ID_ACCESSOR by=$(whoami)" \
  >> /var/log/vault-secret-ids.log 2>/dev/null || true
