#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
LEASE_ID="${1:-}"
PREFIX_REVOKE="${2:-}"  # optional: revoke all leases under a prefix

usage() {
  echo "Usage: $0 <lease-id>"
  echo "  Or:  PREFIX_REVOKE=database/harbor $0 --prefix"
  exit 1
}
[ -z "$LEASE_ID" ] && [ -z "$PREFIX_REVOKE" ] && usage
[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Vault Lease Revocation ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

if [ -n "$PREFIX_REVOKE" ] || [ "$LEASE_ID" = "--prefix" ]; then
  PREFIX="${PREFIX_REVOKE:-$LEASE_ID}"
  echo -e "${YELLOW}[WARN]${NC} Revoking ALL leases under prefix: $PREFIX"
  echo "This will terminate all active credentials for this engine path."
  read -rp "Confirm? [yes/NO]: " CONFIRM
  [ "$CONFIRM" != "yes" ] && { echo "Aborted"; exit 0; }

  vault lease revoke -prefix "$PREFIX" 2>/dev/null && \
    echo -e "$PASS All leases revoked for prefix: $PREFIX" || \
    { echo -e "$FAIL Prefix revocation failed"; exit 1; }
else
  echo "Lease ID: $LEASE_ID"

  # Look up lease info before revoking
  LEASE_INFO=$(vault lease lookup "$LEASE_ID" -format=json 2>/dev/null || echo "{}")
  EXPIRE=$(echo "$LEASE_INFO" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('expire_time','unknown'))
" 2>/dev/null || echo "unknown")
  echo "Lease expiry was: $EXPIRE"

  # Revoke
  vault lease revoke "$LEASE_ID" 2>/dev/null && \
    echo -e "$PASS Lease revoked: $LEASE_ID" || \
    { echo -e "$FAIL Revocation failed — lease may already be expired"; exit 1; }

  # Verify revocation
  VERIFY=$(vault lease lookup "$LEASE_ID" -format=json 2>/dev/null || echo '{"errors":[]}')
  if echo "$VERIFY" | grep -q '"errors"'; then
    echo -e "$PASS Verified: lease no longer exists"
  else
    echo -e "${YELLOW}[WARN]${NC} Lease still visible — may take a moment to propagate"
  fi
fi

echo ""
echo "Log: $(date -u +%Y-%m-%dT%H:%M:%SZ) LEASE_REVOKED ${LEASE_ID:-prefix:${PREFIX_REVOKE:-}} by $(whoami)" \
  >> /var/log/vault-revocations.log 2>/dev/null || true
