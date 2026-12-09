#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

SERVICES_FILE="${SERVICES_FILE:-mtls-services.txt}"
CERTS_DIR="${CERTS_DIR:-/etc/ssl/services}"
REPORT="mtls-coverage-$(date +%Y%m%d).csv"
WARN_EXPIRY_DAYS=30
TOTAL=0; COVERED=0; FINDINGS=0

echo "=== mTLS Coverage Report ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Create example services file if not present
if [ ! -f "$SERVICES_FILE" ]; then
  cat > "$SERVICES_FILE" << 'EOF'
# Service inventory for mTLS coverage check
# Format: service_name  host:port  cert_path  expected_cn
harbor.internal        harbor.internal:443         /etc/docker/certs.d/harbor.internal:443/ca.crt    harbor.internal
vault.internal         vault.internal:8200          /etc/ssl/vault/ca.crt                             vault.internal
spire-server.internal  spire-server.internal:8081   /opt/spire/conf/agent/trust_bundle.pem            spire-server.internal
gitlab.internal        gitlab.internal:443           /etc/ssl/gitlab/ca.crt                           gitlab.internal
EOF
  echo -e "$WARN Created example $SERVICES_FILE — customize for your environment"
fi

echo "service,host,cert_exists,cert_expiry,days_left,cn_match,mtls_enforced,status" > "$REPORT"

NOW_EPOCH=$(date +%s)

while IFS= read -r line; do
  line="${line%%#*}"; [ -z "${line// /}" ] && continue
  read -r SERVICE HOST CERT_PATH EXPECTED_CN <<< "$line" 2>/dev/null || continue
  [ -z "$SERVICE" ] && continue

  ((TOTAL++))
  STATUS="UNCOVERED"
  CERT_EXISTS="no"; EXPIRY="N/A"; DAYS_LEFT="N/A"; CN_MATCH="N/A"; MTLS="unknown"

  # Check cert file exists
  if [ -n "$CERT_PATH" ] && [ -f "$CERT_PATH" ]; then
    CERT_EXISTS="yes"

    # Check expiry
    NOT_AFTER=$(openssl x509 -noout -enddate -in "$CERT_PATH" 2>/dev/null | cut -d= -f2 || echo "")
    if [ -n "$NOT_AFTER" ]; then
      EXPIRY="$NOT_AFTER"
      EXPIRY_EPOCH=$(date -d "$NOT_AFTER" +%s 2>/dev/null || echo "0")
      DAYS_LEFT_INT=$(( (EXPIRY_EPOCH - NOW_EPOCH) / 86400 ))
      DAYS_LEFT="$DAYS_LEFT_INT"

      if [ "$EXPIRY_EPOCH" -lt "$NOW_EPOCH" ]; then
        echo -e "$FAIL $SERVICE: cert EXPIRED on $NOT_AFTER"
        ((FINDINGS++))
        STATUS="EXPIRED"
      elif [ "$DAYS_LEFT_INT" -lt "$WARN_EXPIRY_DAYS" ]; then
        echo -e "$WARN $SERVICE: cert expires in $DAYS_LEFT_INT days ($NOT_AFTER)"
        STATUS="EXPIRING_SOON"
      fi
    fi

    # Check CN
    CERT_CN=$(openssl x509 -noout -subject -in "$CERT_PATH" 2>/dev/null | \
      grep -o "CN=[^,/]*" | cut -d= -f2 || echo "")
    if [ -n "$EXPECTED_CN" ] && [ "$CERT_CN" = "$EXPECTED_CN" ]; then
      CN_MATCH="yes"
    elif [ -n "$EXPECTED_CN" ]; then
      CN_MATCH="no(got:$CERT_CN)"
    fi
  else
    echo -e "$FAIL $SERVICE: certificate not found at ${CERT_PATH:-not configured}"
    ((FINDINGS++))
    STATUS="NO_CERT"
  fi

  # Check if service requires client cert (try connection)
  if [[ "$HOST" =~ : ]]; then
    CONN_HOST="${HOST%:*}"; CONN_PORT="${HOST##*:}"
    TLS_DETAILS=$(echo "Q" | timeout 5 openssl s_client -connect "$HOST" \
      ${CERT_PATH:+-CAfile "$CERT_PATH"} 2>/dev/null || echo "")

    if echo "$TLS_DETAILS" | grep -q "Request CERTIFICATE\|Acceptable client"; then
      MTLS="yes"
      [ "$STATUS" = "UNCOVERED" ] && STATUS="COVERED"
      ((COVERED++))
    elif echo "$TLS_DETAILS" | grep -q "Verify return code: 0"; then
      MTLS="tls_only"
      [ "$STATUS" = "UNCOVERED" ] && STATUS="TLS_NO_CLIENT_CERT"
    else
      MTLS="unreachable"
    fi
  fi

  if [ "$STATUS" = "COVERED" ]; then
    echo -e "$PASS $SERVICE ($HOST): mTLS ✓"
  elif [ "$STATUS" = "UNCOVERED" ]; then
    echo -e "$WARN $SERVICE ($HOST): TLS present but client cert not required"
    ((FINDINGS++))
  fi

  echo "$SERVICE,$HOST,$CERT_EXISTS,$EXPIRY,$DAYS_LEFT,$CN_MATCH,$MTLS,$STATUS" >> "$REPORT"
done < "$SERVICES_FILE"

PCT=$(( TOTAL > 0 ? COVERED * 100 / TOTAL : 0 ))
echo ""
echo "=== Coverage Summary ==="
echo "Services: $TOTAL | mTLS enforced: $COVERED | Coverage: $PCT%"
echo "Findings: $FINDINGS"
echo "Report: $REPORT"
echo ""
[ "$PCT" -lt 80 ] && echo -e "$WARN mTLS coverage below 80% — zero trust network requires mTLS for all service-to-service communication"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
