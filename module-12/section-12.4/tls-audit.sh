#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

SERVICES_FILE="${SERVICES_FILE:-}"
REPORT="tls-audit-$(hostname)-$(date +%Y%m%d).txt"
REPORT_CSV="tls-audit-$(hostname)-$(date +%Y%m%d).csv"
FINDINGS=0

# Default enclave services to audit
DEFAULT_SERVICES=(
  "harbor.internal:443"
  "vault.internal:8200"
  "gitlab.internal:443"
  "prometheus.internal:9090"
  "grafana.internal:3000"
  "loki.internal:3100"
  "alertmanager.internal:9093"
  "spire-server.internal:8081"
)

if [ -n "$SERVICES_FILE" ] && [ -f "$SERVICES_FILE" ]; then
  mapfile -t SERVICES < "$SERVICES_FILE"
else
  SERVICES=("${DEFAULT_SERVICES[@]}")
fi

log() { echo -e "$1" | tee -a "$REPORT"; }

{
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║         TLS Configuration Audit — Enclave Services          ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
  echo "Date:       $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Services:   ${#SERVICES[@]}"
  echo "Reference:  NIST SP 800-52r2, NIST SP 800-53 SC-8/SC-17"
} | tee "$REPORT"
log ""

echo "service,tls_version,cipher_suite,cert_cn,cert_expiry_days,client_cert_required,compliance" > "$REPORT_CSV"

printf "%-35s %-10s %-40s %-10s %-s\n" "SERVICE" "TLS_VER" "CIPHER_SUITE" "CERT_DAYS" "STATUS" | tee -a "$REPORT"
printf "%-35s %-10s %-40s %-10s %-s\n" "-------" "-------" "------------" "---------" "------" | tee -a "$REPORT"

for svc in "${SERVICES[@]}"; do
  [[ "$svc" =~ ^#.*$ ]] || [ -z "$svc" ] && continue
  HOST="${svc%:*}"; PORT="${svc##*:}"

  # Get TLS info via openssl s_client
  TLS_OUTPUT=$(echo "Q" | timeout 8 openssl s_client \
    -connect "$HOST:$PORT" \
    -no_ssl2 -no_ssl3 \
    2>/dev/null || echo "")

  if [ -z "$TLS_OUTPUT" ]; then
    printf "%-35s %-10s %-40s %-10s " "${svc:0:35}" "N/A" "N/A" "N/A" | tee -a "$REPORT"
    echo -e "$WARN UNREACHABLE"
    echo "$svc,N/A,N/A,N/A,N/A,N/A,UNREACHABLE" >> "$REPORT_CSV"
    continue
  fi

  # Extract TLS version
  TLS_VER=$(echo "$TLS_OUTPUT" | grep "Protocol" | head -1 | awk '{print $NF}' || echo "unknown")

  # Extract cipher suite
  CIPHER=$(echo "$TLS_OUTPUT" | grep "^Cipher" | head -1 | awk '{print $NF}' || echo "unknown")

  # Extract certificate info
  CERT_CN=$(echo "$TLS_OUTPUT" | openssl x509 -noout -subject 2>/dev/null | \
    grep -o "CN=[^,/]*" | cut -d= -f2 || echo "unknown")

  CERT_EXPIRY=$(echo "$TLS_OUTPUT" | openssl x509 -noout -enddate 2>/dev/null | \
    cut -d= -f2 || echo "")
  DAYS_LEFT="?"
  if [ -n "$CERT_EXPIRY" ]; then
    EXP_EPOCH=$(date -d "$CERT_EXPIRY" +%s 2>/dev/null || echo "0")
    DAYS_LEFT=$(( (EXP_EPOCH - $(date +%s)) / 86400 ))
  fi

  # Check for client cert requirement
  CLIENT_CERT=$(echo "$TLS_OUTPUT" | grep -c "Request CERTIFICATE\|Acceptable client" || echo "0")
  CLIENT_CERT_REQ=$([ "$CLIENT_CERT" -gt 0 ] && echo "yes" || echo "no")

  # Compliance evaluation
  COMPLIANCE="PASS"
  REASONS=""

  # TLS version check
  if echo "$TLS_VER" | grep -qE "TLSv1\.0|TLSv1\.1|SSLv"; then
    COMPLIANCE="FAIL"
    REASONS="deprecated TLS version ($TLS_VER)"
    ((FINDINGS++))
  elif echo "$TLS_VER" | grep -qE "TLSv1\.2|TLSv1\.3"; then
    : # OK
  fi

  # Cipher suite check — flag weak ciphers
  WEAK_CIPHERS=("RC4" "MD5" "DES" "3DES" "NULL" "EXPORT" "anon" "ADH" "AECDH")
  for weak in "${WEAK_CIPHERS[@]}"; do
    if echo "$CIPHER" | grep -qi "$weak"; then
      COMPLIANCE="FAIL"
      REASONS="${REASONS:+$REASONS, }weak cipher ($CIPHER)"
      ((FINDINGS++))
      break
    fi
  done

  # Certificate expiry warning
  if [[ "$DAYS_LEFT" =~ ^[0-9]+$ ]]; then
    if [ "$DAYS_LEFT" -le 0 ]; then
      COMPLIANCE="FAIL"
      REASONS="${REASONS:+$REASONS, }certificate EXPIRED"
      ((FINDINGS++))
    elif [ "$DAYS_LEFT" -le 7 ]; then
      COMPLIANCE="WARN"
      REASONS="${REASONS:+$REASONS, }cert expires in ${DAYS_LEFT}d"
    elif [ "$DAYS_LEFT" -le 30 ]; then
      [ "$COMPLIANCE" = "PASS" ] && COMPLIANCE="WARN"
      REASONS="${REASONS:+$REASONS, }cert expires in ${DAYS_LEFT}d"
    fi
  fi

  # Display
  printf "%-35s %-10s %-40s %-10s " "${svc:0:35}" "$TLS_VER" "${CIPHER:0:40}" "${DAYS_LEFT}d" | tee -a "$REPORT"
  case "$COMPLIANCE" in
    "PASS") echo -e "$PASS" ;;
    "WARN") echo -e "$WARN $REASONS" ;;
    "FAIL") echo -e "$FAIL $REASONS" ;;
  esac

  echo "$svc,$TLS_VER,$CIPHER,$CERT_CN,$DAYS_LEFT,$CLIENT_CERT_REQ,$COMPLIANCE" >> "$REPORT_CSV"
done

log ""
log "═══ TLS Audit Summary ==="
log "Services audited: ${#SERVICES[@]}"
log "Findings: $FINDINGS"
log "Text report: $REPORT"
log "CSV report:  $REPORT_CSV"
log ""
log "NIST SP 800-52r2 requirements:"
log "  - TLS 1.2 minimum (TLS 1.3 preferred)"
log "  - ECDHE key exchange for perfect forward secrecy"
log "  - AES-128/256 GCM or ChaCha20-Poly1305 ciphers"
log "  - No RC4, DES, 3DES, MD5, NULL, EXPORT, anonymous"

[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
