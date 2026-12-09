#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

SERVICE_NAME="${1:-}"
SANS="${2:-}"  # Comma-separated SANs: DNS:harbor.internal,IP:10.0.0.10
CA_DIR="${CA_DIR:-/etc/pki/airgap-ca}"
CERT_DIR="${CERT_DIR:-/etc/ssl/services}"
DAYS="${DAYS:-365}"

usage() {
  echo "Usage: $0 <service-name> <SANs>"
  echo "  SANs: comma-separated, e.g.: DNS:harbor.internal,DNS:harbor,IP:10.0.0.10"
  exit 1
}
[ -z "$SERVICE_NAME" ] || [ -z "$SANS" ] && usage

INT_KEY="$CA_DIR/intermediate/private/intermediate.key"
INT_CERT="$CA_DIR/intermediate/certs/intermediate.crt"
INT_CHAIN="$CA_DIR/intermediate/certs/ca-chain.crt"

[ ! -f "$INT_KEY" ]  && { echo -e "${RED}[ERROR]${NC} Intermediate CA key not found — run create-internal-ca.sh first"; exit 1; }

mkdir -p "$CERT_DIR/$SERVICE_NAME"
SVCKEY="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME.key"
SVCCSR="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME.csr"
SVCCERT="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME.crt"
SVCCHAIN="$CERT_DIR/$SERVICE_NAME/$SERVICE_NAME-fullchain.crt"

echo "=== Issue Service Certificate ==="
echo "Service: $SERVICE_NAME"
echo "SANs: $SANS"
echo "Validity: $DAYS days"

# Generate service key
openssl genrsa -out "$SVCKEY" 2048 2>/dev/null
chmod 600 "$SVCKEY"

# Generate CSR
openssl req -new -sha256 \
  -key "$SVCKEY" \
  -subj "/CN=$SERVICE_NAME" \
  -out "$SVCCSR" 2>/dev/null

# Build SAN extension
EXT_FILE=$(mktemp)
{
  echo "[v3_req]"
  echo "authorityKeyIdentifier=keyid,issuer"
  echo "basicConstraints=CA:FALSE"
  echo "keyUsage=digitalSignature,keyEncipherment"
  echo "extendedKeyUsage=serverAuth,clientAuth"
  echo "subjectAltName=${SANS}"
} > "$EXT_FILE"

# Sign with intermediate CA
openssl x509 -req -sha256 -days "$DAYS" \
  -in "$SVCCSR" \
  -CA "$INT_CERT" -CAkey "$INT_KEY" -CAcreateserial \
  -extfile "$EXT_FILE" -extensions v3_req \
  -out "$SVCCERT" 2>/dev/null
rm -f "$EXT_FILE"

# Create full chain (cert + intermediate + root)
cat "$SVCCERT" "$INT_CHAIN" > "$SVCCHAIN"

EXPIRY=$(openssl x509 -noout -enddate -in "$SVCCERT" | cut -d= -f2)

# Verify chain
if openssl verify -CAfile "$CA_DIR/intermediate/certs/ca-chain.crt" "$SVCCERT" &>/dev/null 2>&1; then
  echo -e "${GREEN}[PASS]${NC} Certificate chain: valid"
else
  echo -e "${RED}[FAIL]${NC} Certificate chain verification failed"
  exit 1
fi

echo ""
echo -e "${GREEN}[PASS]${NC} Certificate issued for $SERVICE_NAME"
echo "  Key:       $SVCKEY"
echo "  Cert:      $SVCCERT"
echo "  Fullchain: $SVCCHAIN"
echo "  Expires:   $EXPIRY"
echo "  SANs:      $SANS"
