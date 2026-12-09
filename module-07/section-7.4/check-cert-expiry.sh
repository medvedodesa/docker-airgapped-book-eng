#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

CERT_DIRS=(
  "/etc/ssl/services"
  "/etc/harbor/certs"
  "/etc/vault/tls"
  "/etc/gitlab/ssl"
  "/etc/docker/certs.d"
  "${CERT_DIR:-}"
)
WARN_DAYS="${WARN_DAYS:-30}"
FAIL_DAYS="${FAIL_DAYS:-7}"
FINDINGS=0

echo "=== Certificate Expiry Check ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Warn at: ${WARN_DAYS}d | Fail at: ${FAIL_DAYS}d"
echo ""

NOW_EPOCH=$(date +%s)

check_cert() {
  local cert_file="$1"
  [ ! -f "$cert_file" ] && return

  NOT_AFTER=$(openssl x509 -noout -enddate -in "$cert_file" 2>/dev/null | cut -d= -f2 || echo "")
  [ -z "$NOT_AFTER" ] && return

  EXPIRY_EPOCH=$(date -d "$NOT_AFTER" +%s 2>/dev/null || \
                 date -j -f "%b %d %T %Y %Z" "$NOT_AFTER" +%s 2>/dev/null || echo "0")
  DAYS_LEFT=$(( (EXPIRY_EPOCH - NOW_EPOCH) / 86400 ))

  CN=$(openssl x509 -noout -subject -in "$cert_file" 2>/dev/null | grep -o "CN=[^,/]*" | cut -d= -f2 || echo "unknown")

  if [ "$EXPIRY_EPOCH" -lt "$NOW_EPOCH" ]; then
    echo -e "$FAIL ${cert_file##*/}: EXPIRED ($NOT_AFTER) CN=$CN"
    ((FINDINGS++))
  elif [ "$DAYS_LEFT" -le "$FAIL_DAYS" ]; then
    echo -e "$FAIL ${cert_file##*/}: expires in $DAYS_LEFT days ($NOT_AFTER) CN=$CN"
    ((FINDINGS++))
  elif [ "$DAYS_LEFT" -le "$WARN_DAYS" ]; then
    echo -e "$WARN ${cert_file##*/}: expires in $DAYS_LEFT days ($NOT_AFTER) CN=$CN"
  else
    echo -e "$PASS ${cert_file##*/}: valid $DAYS_LEFT days ($NOT_AFTER) CN=$CN"
  fi
}

CERTS_FOUND=0

for dir in "${CERT_DIRS[@]}"; do
  [ -z "$dir" ] && continue
  [ ! -d "$dir" ] && continue

  mapfile -t CERTS < <(find "$dir" -name "*.crt" -o -name "*.pem" -o -name "*.cer" 2>/dev/null | \
    grep -v "ca-bundle\|ca-certificates")

  if [ "${#CERTS[@]}" -gt 0 ]; then
    echo "--- $dir ---"
    for cert in "${CERTS[@]}"; do
      check_cert "$cert"
      ((CERTS_FOUND++))
    done
    echo ""
  fi
done

# Also check live TLS endpoints
SERVICES=(
  "harbor.internal:443"
  "vault.internal:8200"
  "gitlab.internal:443"
)

echo "--- Live TLS Endpoints ---"
for svc in "${SERVICES[@]}"; do
  HOST="${svc%:*}"; PORT="${svc##*:}"
  CERT=$(echo "Q" | timeout 5 openssl s_client -connect "$svc" 2>/dev/null | \
    openssl x509 2>/dev/null || echo "")
  if [ -n "$CERT" ]; then
    echo "$CERT" > /tmp/check-cert-$$.pem
    check_cert /tmp/check-cert-$$.pem
    rm -f /tmp/check-cert-$$.pem
    ((CERTS_FOUND++))
  else
    echo -e "${YELLOW}[SKIP]${NC} $svc: not reachable"
  fi
done

echo ""
echo "=== Summary ==="
echo "Certificates checked: $CERTS_FOUND | Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
