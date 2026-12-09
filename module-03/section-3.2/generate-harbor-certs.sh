#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOSTNAME="${HARBOR_HOSTNAME:-harbor.internal}"
CERT_DIR="${CERT_DIR:-/etc/harbor/certs}"
DAYS="${DAYS:-365}"
CA_DAYS="${CA_DAYS:-3650}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }

mkdir -p "$CERT_DIR"
cd "$CERT_DIR"

log "=== Harbor TLS Certificate Generation (TEMPORARY) ==="
warn "IMPORTANT: This script generates SELF-SIGNED certificates for initial deployment ONLY."
warn "           Replace with certificates from Vault PKI (module 7) before production."
warn "           Document replacement plan and expiry date for audit trail."
log ""
log "Hostname: $HARBOR_HOSTNAME"
log "Cert dir: $CERT_DIR"
log "Validity: ${DAYS} days (CA: ${CA_DAYS} days)"

# Generate CA key and certificate
log ""
log "--- Generating CA Key and Certificate ---"
openssl genrsa -out ca.key 4096 2>/dev/null
openssl req -new -x509 -days "$CA_DAYS" -key ca.key \
  -subj "/C=US/ST=DC/O=AirGap Enclave CA/CN=Harbor Enclave Root CA" \
  -out ca.crt 2>/dev/null
log "CA: $CERT_DIR/ca.crt (valid ${CA_DAYS} days)"

# Generate server key and CSR
log ""
log "--- Generating Server Key and Certificate ---"
openssl genrsa -out harbor.key 4096 2>/dev/null
openssl req -new -key harbor.key \
  -subj "/C=US/ST=DC/O=AirGap Enclave/CN=$HARBOR_HOSTNAME" \
  -out harbor.csr 2>/dev/null

# v3 extensions with SAN
cat > harbor-ext.cnf << EOF
[v3_req]
authorityKeyIdentifier=keyid,issuer
basicConstraints=CA:FALSE
keyUsage=digitalSignature, nonRepudiation, keyEncipherment, dataEncipherment
extendedKeyUsage=serverAuth
subjectAltName=@alt_names

[alt_names]
DNS.1=$HARBOR_HOSTNAME
DNS.2=harbor
IP.1=127.0.0.1
EOF

openssl x509 -req -days "$DAYS" -sha256 \
  -in harbor.csr \
  -CA ca.crt -CAkey ca.key -CAcreateserial \
  -extfile harbor-ext.cnf -extensions v3_req \
  -out harbor.crt 2>/dev/null

rm -f harbor.csr harbor-ext.cnf ca.srl

# Set permissions
chmod 600 ca.key harbor.key
chmod 644 ca.crt harbor.crt

# Verify
EXPIRY=$(openssl x509 -noout -enddate -in harbor.crt | cut -d= -f2)
log ""
echo -e "${GREEN}[PASS]${NC} Certificates generated successfully"
echo "  CA cert:      $CERT_DIR/ca.crt"
echo "  Harbor cert:  $CERT_DIR/harbor.crt  (expires: $EXPIRY)"
echo "  Harbor key:   $CERT_DIR/harbor.key"
echo ""
warn "REQUIRED ACTION: Schedule replacement with Vault PKI certificate."
warn "Expiry date: $EXPIRY — add a Jira/ServiceNow ticket for replacement before expiry."
warn "Record in ATO documentation as temporary exception with expiration date."

# Record expiry for audit
echo "TEMPORARY_CERT $(date +%Y%m%d) EXPIRES_$(date -d "+${DAYS} days" +%Y%m%d 2>/dev/null || date -v "+${DAYS}d" +%Y%m%d) $HARBOR_HOSTNAME" \
  >> /var/log/harbor-cert-audit.log 2>/dev/null || true
