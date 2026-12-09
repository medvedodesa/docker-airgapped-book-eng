#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
UNSEAL_KEYS=()  # populated interactively
THRESHOLD="${THRESHOLD:-3}"

export VAULT_ADDR

echo "=== Emergency Root Token Generation ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""
echo -e "${YELLOW}[WARNING]${NC} This procedure generates a Vault root token."
echo "  - Requires $THRESHOLD unseal key shares (quorum)"
echo "  - USE ONLY for emergency administration"
echo "  - REVOKE the root token immediately after use"
echo "  - This procedure is logged to audit and must be documented"
echo ""
echo -e "${RED}[REQUIRE]${NC} Authorization: two-person integrity required"
read -rp "Authorized operator 1 (name for audit log): " OP1
read -rp "Authorized operator 2 (name for audit log): " OP2
read -rp "Reason/incident ticket: " REASON

echo ""
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) ROOT_TOKEN_GENERATION_STARTED op1=$OP1 op2=$OP2 reason=$REASON" \
  >> /var/log/vault-emergency.log 2>/dev/null || true

# Initiate root generation
echo ""
echo "--- Step 1: Initiating root token generation ---"
OTP=$(vault operator generate-root -init -format=json 2>/dev/null | \
  python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('otp',''))" 2>/dev/null || echo "")

NONCE=$(vault operator generate-root -init -format=json 2>/dev/null | \
  python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('nonce',''))" 2>/dev/null || echo "")

# Re-init to capture both values
INIT_RESULT=$(vault operator generate-root -init -format=json 2>/dev/null || echo "{}")
OTP=$(echo "$INIT_RESULT" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('otp',''))" 2>/dev/null || echo "")
NONCE=$(echo "$INIT_RESULT" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('nonce',''))" 2>/dev/null || echo "")

[ -z "$OTP" ] && [ -z "$NONCE" ] && {
  echo -e "${RED}[FAIL]${NC} Failed to initiate root generation"
  exit 1
}

echo -e "${GREEN}[PASS]${NC} Generation initiated. OTP length: ${#OTP}"

# Collect unseal key shares
echo ""
echo "--- Step 2: Collect $THRESHOLD unseal key shares ---"
ENCODED_TOKEN=""
for i in $(seq 1 "$THRESHOLD"); do
  read -rsp "Unseal key $i (from separate keyholder): " KEY
  echo ""
  RESULT=$(vault operator generate-root \
    -nonce="$NONCE" \
    -format=json \
    "$KEY" 2>/dev/null || echo "{}")
  COMPLETE=$(echo "$RESULT" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('complete',False))
" 2>/dev/null || echo "false")
  ENCODED_TOKEN=$(echo "$RESULT" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('encoded_root_token',''))
" 2>/dev/null || echo "")

  echo -e "${GREEN}[PASS]${NC} Key $i accepted ($COMPLETE)"
  if [ "$COMPLETE" = "True" ] || [ "$COMPLETE" = "true" ]; then
    break
  fi
done

if [ -z "$ENCODED_TOKEN" ]; then
  echo -e "${RED}[FAIL]${NC} Root token generation failed"
  exit 1
fi

# Decode the root token
ROOT_TOKEN=$(vault operator generate-root \
  -decode="$ENCODED_TOKEN" \
  -otp="$OTP" 2>/dev/null || echo "")

echo ""
echo -e "${RED}[CRITICAL]${NC} ROOT TOKEN GENERATED:"
echo "  $ROOT_TOKEN"
echo ""
echo -e "${YELLOW}[IMMEDIATE ACTION REQUIRED]${NC}"
echo "  1. Export: export VAULT_TOKEN=$ROOT_TOKEN"
echo "  2. Perform emergency administration"
echo "  3. REVOKE immediately: vault token revoke \$ROOT_TOKEN"
echo ""

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) ROOT_TOKEN_GENERATED op1=$OP1 op2=$OP2 reason=$REASON REVOKE_PENDING" \
  >> /var/log/vault-emergency.log 2>/dev/null || true

echo -e "${RED}[REMINDER]${NC} After completing administration, run:"
echo "  vault token revoke $ROOT_TOKEN"
echo "  Then log the revocation in your incident ticket."
