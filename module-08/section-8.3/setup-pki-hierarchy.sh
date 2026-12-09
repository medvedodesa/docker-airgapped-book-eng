#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
DOMAIN="${DOMAIN:-airgap.local}"
ORG="${ORG:-AirGap Enclave}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ -z "$VAULT_TOKEN" ] && fail "Set VAULT_TOKEN"
export VAULT_ADDR VAULT_TOKEN

log "=== Vault PKI Two-Level Hierarchy Setup ==="
log "Domain: $DOMAIN | Org: $ORG"

# Enable Root PKI engine
log ""
log "--- Root CA ---"
vault secrets enable -path=pki pki 2>/dev/null || log "pki already enabled"
vault secrets tune -max-lease-ttl=87600h pki 2>/dev/null

# Generate Root CA
ROOT_CERT=$(vault write -format=json pki/root/generate/internal \
  common_name="$ORG Root CA" \
  organization="$ORG" \
  country="US" \
  ttl=87600h \
  key_type=rsa key_bits=4096 2>/dev/null | \
  python3 -c "import json,sys; print(json.load(sys.stdin)['data']['certificate'])" 2>/dev/null || echo "")

if [ -n "$ROOT_CERT" ]; then
  echo "$ROOT_CERT" > /tmp/vault-root-ca.crt
  log "Root CA generated"
else
  log "Root CA may already exist — continuing"
fi

vault write pki/config/urls \
  issuing_certificates="$VAULT_ADDR/v1/pki/ca" \
  crl_distribution_points="$VAULT_ADDR/v1/pki/crl" 2>/dev/null

# Enable Intermediate PKI engine
log ""
log "--- Intermediate CA ---"
vault secrets enable -path=pki_int pki 2>/dev/null || log "pki_int already enabled"
vault secrets tune -max-lease-ttl=43800h pki_int 2>/dev/null

# Generate Intermediate CSR
INT_CSR=$(vault write -format=json pki_int/intermediate/generate/internal \
  common_name="$ORG Intermediate CA" \
  organization="$ORG" \
  country="US" \
  ttl=43800h \
  key_type=rsa key_bits=4096 2>/dev/null | \
  python3 -c "import json,sys; print(json.load(sys.stdin)['data']['csr'])" 2>/dev/null || echo "")

if [ -n "$INT_CSR" ]; then
  # Sign intermediate with root
  INT_CERT=$(vault write -format=json pki/root/sign-intermediate \
    csr="$INT_CSR" \
    common_name="$ORG Intermediate CA" \
    format=pem_bundle \
    ttl=43800h 2>/dev/null | \
    python3 -c "import json,sys; print(json.load(sys.stdin)['data']['certificate'])" 2>/dev/null || echo "")

  if [ -n "$INT_CERT" ]; then
    # Import signed certificate back
    vault write pki_int/intermediate/set-signed certificate="$INT_CERT" 2>/dev/null
    log "Intermediate CA signed and imported"
  fi
fi

vault write pki_int/config/urls \
  issuing_certificates="$VAULT_ADDR/v1/pki_int/ca" \
  crl_distribution_points="$VAULT_ADDR/v1/pki_int/crl" 2>/dev/null

# Create base roles for internal services
log ""
log "--- PKI Roles ---"
declare -A ROLES=(
  ["internal-server"]="$DOMAIN,*.$DOMAIN"
  ["internal-client"]="$DOMAIN"
  ["harbor"]="harbor.internal,harbor.$DOMAIN"
  ["vault"]="vault.internal,vault.$DOMAIN"
  ["gitlab"]="gitlab.internal,gitlab.$DOMAIN"
)

for role in "${!ROLES[@]}"; do
  DOMAINS="${ROLES[$role]}"
  vault write "pki_int/roles/$role" \
    allowed_domains="$DOMAINS" \
    allow_subdomains=true \
    allow_bare_domains=true \
    max_ttl=8760h \
    ttl=720h \
    key_type=rsa \
    key_bits=2048 \
    require_cn=false 2>/dev/null
  log "Role created: $role (allowed: $DOMAINS)"
done

echo ""
echo -e "${GREEN}[PASS]${NC} PKI hierarchy ready"
echo "  Root CA:         pki/ca"
echo "  Intermediate CA: pki_int/ca"
echo "  Issue cert:      vault write pki_int/issue/<role> common_name=<host>"
