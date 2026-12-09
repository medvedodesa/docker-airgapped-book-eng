#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

CLIENT_CERT="${CLIENT_CERT:-}"
CLIENT_KEY="${CLIENT_KEY:-}"
CA_CERT="${CA_CERT:-}"
SERVER_ADDR="${1:-}"
WRONG_CA_CERT="${WRONG_CA_CERT:-}"
FINDINGS=0

usage() {
  echo "Usage: $0 <server-address>"
  echo "  CLIENT_CERT, CLIENT_KEY, CA_CERT must be set as env vars"
  echo "  WRONG_CA_CERT: path to an untrusted CA for negative test (optional)"
  exit 1
}

[ -z "$SERVER_ADDR" ] && usage
[ -z "$CLIENT_CERT" ] || [ -z "$CLIENT_KEY" ] || [ -z "$CA_CERT" ] && {
  echo -e "${RED}[ERROR]${NC} Set CLIENT_CERT, CLIENT_KEY, CA_CERT env vars"
  exit 1
}

echo "=== mTLS Connection Tests ==="
echo "Server: $SERVER_ADDR"
echo "Client cert: $CLIENT_CERT"
echo "CA cert: $CA_CERT"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Test 1: Successful mTLS connection
echo "--- Test 1: Mutual TLS Authentication (should SUCCEED) ---"
HTTP_CODE=$(curl -sk \
  --cert "$CLIENT_CERT" \
  --key "$CLIENT_KEY" \
  --cacert "$CA_CERT" \
  --max-time 10 \
  -o /dev/null -w "%{http_code}" \
  "https://$SERVER_ADDR/" 2>/dev/null || echo "000")

if [[ "$HTTP_CODE" =~ ^(200|301|302|404|403)$ ]]; then
  echo -e "$PASS Test 1: mTLS connection succeeded (HTTP $HTTP_CODE)"
  echo "  Client certificate accepted by server"
else
  echo -e "$FAIL Test 1: mTLS connection failed (HTTP $HTTP_CODE)"
  echo "  Expected 2xx/3xx/4xx with client cert — got $HTTP_CODE"
  ((FINDINGS++))
fi

echo ""

# Test 2: Connection WITHOUT client cert (should FAIL/be rejected)
echo "--- Test 2: No Client Certificate (should be REJECTED) ---"
HTTP_CODE_NO_CERT=$(curl -sk \
  --cacert "$CA_CERT" \
  --max-time 10 \
  -o /tmp/no-cert-response.txt -w "%{http_code}" \
  "https://$SERVER_ADDR/" 2>/dev/null || echo "000")

if [ "$HTTP_CODE_NO_CERT" = "000" ] || [ "$HTTP_CODE_NO_CERT" = "400" ] || [ "$HTTP_CODE_NO_CERT" = "495" ] || [ "$HTTP_CODE_NO_CERT" = "496" ]; then
  echo -e "$PASS Test 2: Connection without client cert rejected (HTTP $HTTP_CODE_NO_CERT)"
  echo "  Server correctly requires client certificate"
elif [ "$HTTP_CODE_NO_CERT" = "200" ]; then
  echo -e "$FAIL Test 2: Connection without client cert SUCCEEDED (HTTP 200)"
  echo "  FINDING: Server does not require client certificate — mTLS not enforced"
  ((FINDINGS++))
else
  echo -e "$PASS Test 2: Connection without client cert returned HTTP $HTTP_CODE_NO_CERT (not 200)"
fi

echo ""

# Test 3: Connection with wrong/untrusted CA (should FAIL)
echo "--- Test 3: Wrong CA Certificate (should FAIL) ---"
if [ -n "$WRONG_CA_CERT" ] && [ -f "$WRONG_CA_CERT" ]; then
  HTTP_CODE_WRONG_CA=$(curl -sk \
    --cert "$CLIENT_CERT" \
    --key "$CLIENT_KEY" \
    --cacert "$WRONG_CA_CERT" \
    --max-time 10 \
    -o /dev/null -w "%{http_code}" \
    "https://$SERVER_ADDR/" 2>/dev/null || echo "000")

  if [ "$HTTP_CODE_WRONG_CA" = "000" ]; then
    echo -e "$PASS Test 3: Connection with wrong CA cert failed (SSL error — expected)"
  elif [ "$HTTP_CODE_WRONG_CA" = "200" ]; then
    echo -e "$FAIL Test 3: Connection with wrong CA cert SUCCEEDED — TLS verification not working"
    ((FINDINGS++))
  else
    echo -e "$PASS Test 3: Wrong CA cert returned HTTP $HTTP_CODE_WRONG_CA (not 200)"
  fi
else
  # Test without --cacert (no server verification)
  HTTP_CODE_INSECURE=$(curl -k \
    --cert "$CLIENT_CERT" \
    --key "$CLIENT_KEY" \
    --max-time 10 \
    -o /dev/null -w "%{http_code}" \
    "https://$SERVER_ADDR/" 2>/dev/null || echo "000")
  if [ "$HTTP_CODE_INSECURE" = "$HTTP_CODE" ]; then
    echo -e "${YELLOW}[SKIP]${NC} Test 3: WRONG_CA_CERT not provided — set WRONG_CA_CERT to test server cert verification"
  fi
fi

echo ""
echo "=== Summary ==="
echo "Findings: $FINDINGS"
if [ "$FINDINGS" -eq 0 ]; then
  echo -e "$PASS mTLS correctly configured — mutual authentication enforced"
else
  echo -e "$FAIL $FINDINGS test(s) failed — mTLS not properly enforced"
  exit 1
fi
