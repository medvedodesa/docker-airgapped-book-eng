#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

SERVER_ADDR="${1:-}"
CLIENT_CERT="${CLIENT_CERT:-}"
CLIENT_KEY="${CLIENT_KEY:-}"
CA_CERT="${CA_CERT:-}"

usage() {
  echo "Usage: $0 <host:port>"
  echo "  CLIENT_CERT, CLIENT_KEY, CA_CERT: env vars for mTLS test"
  exit 1
}
[ -z "$SERVER_ADDR" ] && usage

HOST="${SERVER_ADDR%:*}"; PORT="${SERVER_ADDR##*:}"
[ "$PORT" = "$HOST" ] && PORT="443"

echo "=== mTLS Handshake Diagnostics (5-Step) ==="
echo "Target: $HOST:$PORT | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Step 1: TLS version and cipher suite
echo "--- Step 1: TLS Negotiation ---"
TLS_INFO=$(echo "Q" | openssl s_client -connect "$HOST:$PORT" \
  ${CA_CERT:+-CAfile "$CA_CERT"} \
  -no_ssl3 -no_tls1 -no_tls1_1 \
  2>/dev/null || true)

TLS_VER=$(echo "$TLS_INFO" | grep "Protocol" | head -1 | awk '{print $NF}')
CIPHER=$(echo "$TLS_INFO" | grep "Cipher" | head -1 | awk '{print $NF}')
VERIFY=$(echo "$TLS_INFO" | grep "Verify return code" | head -1)

if echo "$TLS_VER" | grep -qE "TLSv1\.[23]"; then
  echo -e "$PASS TLS version: $TLS_VER"
elif [ -n "$TLS_VER" ]; then
  echo -e "$FAIL TLS version: $TLS_VER — TLS 1.2 or 1.3 required"
else
  echo -e "$WARN TLS version: unknown — cannot connect to $HOST:$PORT"
fi
[ -n "$CIPHER" ] && echo "  Cipher: $CIPHER"

echo ""

# Step 2: Certificate chain verification
echo "--- Step 2: Certificate Chain ---"
CHAIN_OUTPUT=$(echo "Q" | openssl s_client -connect "$HOST:$PORT" \
  ${CA_CERT:+-CAfile "$CA_CERT"} \
  -showcerts 2>/dev/null || echo "")

CERT_COUNT=$(echo "$CHAIN_OUTPUT" | grep -c "BEGIN CERTIFICATE" || echo "0")
echo "  Chain depth: $CERT_COUNT certificate(s)"

if echo "$CHAIN_OUTPUT" | grep -q "Verify return code: 0 (ok)"; then
  echo -e "$PASS Certificate chain: valid"
else
  VERIFY_CODE=$(echo "$CHAIN_OUTPUT" | grep "Verify return code" | head -1 || echo "unknown")
  echo -e "$FAIL Certificate chain: $VERIFY_CODE"
fi

echo ""

# Step 3: Certificate expiry
echo "--- Step 3: Certificate Expiry ---"
SERVER_CERT=$(echo "Q" | openssl s_client -connect "$HOST:$PORT" 2>/dev/null | \
  openssl x509 2>/dev/null || echo "")

if [ -n "$SERVER_CERT" ]; then
  NOT_AFTER=$(echo "$SERVER_CERT" | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
  NOT_BEFORE=$(echo "$SERVER_CERT" | openssl x509 -noout -startdate 2>/dev/null | cut -d= -f2)
  EXPIRY_EPOCH=$(date -d "$NOT_AFTER" +%s 2>/dev/null || \
                 date -j -f "%b %d %T %Y %Z" "$NOT_AFTER" +%s 2>/dev/null || echo "0")
  NOW_EPOCH=$(date +%s)
  DAYS_LEFT=$(( (EXPIRY_EPOCH - NOW_EPOCH) / 86400 ))

  echo "  Valid from: $NOT_BEFORE"
  echo "  Expires:    $NOT_AFTER"

  if [ "$EXPIRY_EPOCH" -lt "$NOW_EPOCH" ]; then
    echo -e "$FAIL Certificate EXPIRED on $NOT_AFTER"
  elif [ "$DAYS_LEFT" -lt 14 ]; then
    echo -e "$FAIL Certificate expires in $DAYS_LEFT days — renew immediately"
  elif [ "$DAYS_LEFT" -lt 30 ]; then
    echo -e "$WARN Certificate expires in $DAYS_LEFT days — schedule renewal"
  else
    echo -e "$PASS Certificate valid for $DAYS_LEFT more days"
  fi
else
  echo -e "$WARN Cannot retrieve server certificate"
fi

echo ""

# Step 4: CN / SAN verification
echo "--- Step 4: CN and SAN Match ---"
if [ -n "$SERVER_CERT" ]; then
  CN=$(echo "$SERVER_CERT" | openssl x509 -noout -subject 2>/dev/null | grep -o "CN=[^,/]*" | cut -d= -f2 || echo "")
  SANS=$(echo "$SERVER_CERT" | openssl x509 -noout -ext subjectAltName 2>/dev/null | grep -v "Subject" || echo "")
  echo "  CN: ${CN:-none}"
  echo "  SANs: ${SANS:-none}"

  if echo "$CN $SANS" | grep -q "$HOST"; then
    echo -e "$PASS Hostname $HOST matches CN or SAN"
  else
    echo -e "$WARN Hostname $HOST not found in CN or SAN — browser/client will reject"
  fi
fi

echo ""

# Step 5: PostgreSQL pg_hba.conf (if target is a DB port)
echo "--- Step 5: PostgreSQL mTLS Configuration ---"
if [ "$PORT" = "5432" ] || [ "$PORT" = "5433" ]; then
  PG_HBA=$(find /etc/postgresql /var/lib/pgsql -name "pg_hba.conf" 2>/dev/null | head -1 || echo "")
  if [ -n "$PG_HBA" ]; then
    if grep -q "clientcert=verify-full\|cert" "$PG_HBA" 2>/dev/null; then
      echo -e "$PASS pg_hba.conf: clientcert=verify-full or cert method configured"
      grep -E "hostssl|cert" "$PG_HBA" | grep -v "^#"
    else
      echo -e "$WARN pg_hba.conf: no clientcert=verify-full entry found for mTLS enforcement"
    fi
  else
    echo -e "${YELLOW}[SKIP]${NC} pg_hba.conf not found locally — verify on PostgreSQL host"
  fi
else
  echo -e "${YELLOW}[SKIP]${NC} Not a PostgreSQL port — skipping pg_hba.conf check"
fi
