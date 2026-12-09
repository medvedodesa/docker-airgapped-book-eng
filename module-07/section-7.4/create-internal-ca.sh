#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

CA_DIR="${CA_DIR:-/etc/pki/airgap-ca}"
ORG="${ORG:-AirGap Enclave}"
COUNTRY="${COUNTRY:-US}"
ROOT_DAYS="${ROOT_DAYS:-3650}"
INT_DAYS="${INT_DAYS:-1825}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

mkdir -p "$CA_DIR/root/private" "$CA_DIR/root/certs" \
         "$CA_DIR/intermediate/private" "$CA_DIR/intermediate/certs" \
         "$CA_DIR/intermediate/csr" "$CA_DIR/issued"

chmod 700 "$CA_DIR/root/private" "$CA_DIR/intermediate/private"

log "=== Two-Level PKI Hierarchy Setup ==="
log "CA directory: $CA_DIR"
log "Organization: $ORG"

# Root CA
log ""
log "--- Generating Root CA ---"
ROOT_KEY="$CA_DIR/root/private/root.key"
ROOT_CERT="$CA_DIR/root/certs/root.crt"

openssl genrsa -out "$ROOT_KEY" 4096 2>/dev/null
chmod 600 "$ROOT_KEY"

openssl req -new -x509 -sha256 -days "$ROOT_DAYS" \
  -key "$ROOT_KEY" \
  -subj "/C=$COUNTRY/O=$ORG/CN=$ORG Root CA" \
  -extensions v3_ca \
  -out "$ROOT_CERT" 2>/dev/null

ROOT_EXPIRY=$(openssl x509 -noout -enddate -in "$ROOT_CERT" | cut -d= -f2)
log "Root CA: $ROOT_CERT (expires: $ROOT_EXPIRY)"

# Intermediate CA
log ""
log "--- Generating Intermediate CA ---"
INT_KEY="$CA_DIR/intermediate/private/intermediate.key"
INT_CSR="$CA_DIR/intermediate/csr/intermediate.csr"
INT_CERT="$CA_DIR/intermediate/certs/intermediate.crt"
INT_CHAIN="$CA_DIR/intermediate/certs/ca-chain.crt"

openssl genrsa -out "$INT_KEY" 4096 2>/dev/null
chmod 600 "$INT_KEY"

openssl req -new -sha256 \
  -key "$INT_KEY" \
  -subj "/C=$COUNTRY/O=$ORG/CN=$ORG Intermediate CA" \
  -out "$INT_CSR" 2>/dev/null

# Sign intermediate CA with root CA
cat > /tmp/int-ca-ext.cnf << 'EOF'
[v3_intermediate_ca]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
basicConstraints = critical, CA:true, pathlen:0
keyUsage = critical, digitalSignature, cRLSign, keyCertSign
EOF

openssl x509 -req -sha256 -days "$INT_DAYS" \
  -in "$INT_CSR" \
  -CA "$ROOT_CERT" -CAkey "$ROOT_KEY" -CAcreateserial \
  -extfile /tmp/int-ca-ext.cnf -extensions v3_intermediate_ca \
  -out "$INT_CERT" 2>/dev/null
rm -f /tmp/int-ca-ext.cnf

# Create CA chain
cat "$INT_CERT" "$ROOT_CERT" > "$INT_CHAIN"

INT_EXPIRY=$(openssl x509 -noout -enddate -in "$INT_CERT" | cut -d= -f2)
log "Intermediate CA: $INT_CERT (expires: $INT_EXPIRY)"
log "CA chain: $INT_CHAIN"

# Install root CA in system trust store
if [ -d /etc/pki/ca-trust/source/anchors ]; then
  cp "$ROOT_CERT" /etc/pki/ca-trust/source/anchors/airgap-root-ca.crt
  update-ca-trust 2>/dev/null
  log "Root CA installed in RHEL system trust store"
elif [ -d /usr/local/share/ca-certificates ]; then
  cp "$ROOT_CERT" /usr/local/share/ca-certificates/airgap-root-ca.crt
  update-ca-certificates 2>/dev/null
  log "Root CA installed in Debian system trust store"
fi

echo ""
echo -e "${GREEN}[PASS]${NC} PKI hierarchy created"
echo "  Root CA:         $ROOT_CERT"
echo "  Intermediate CA: $INT_CERT"
echo "  CA chain:        $INT_CHAIN"
echo ""
warn "Keep root CA private key offline: $ROOT_KEY"
warn "Use intermediate CA (issue-service-cert.sh) for all service certificates."
