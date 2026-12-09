#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
FINDINGS=0
PKI_MOUNTS=("pki" "pki_int")

echo "=== CRL Distribution Point Accessibility Check ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

for mount in "${PKI_MOUNTS[@]}"; do
  echo "--- PKI Mount: $mount ---"

  # Get CRL distribution URL from Vault
  CRL_URL="$VAULT_ADDR/v1/$mount/crl"
  CA_URL="$VAULT_ADDR/v1/$mount/ca"

  # Check CA endpoint
  CA_HTTP=$(curl -sk -o /dev/null -w "%{http_code}" --max-time 5 "$CA_URL" 2>/dev/null || echo "000")
  if [[ "$CA_HTTP" =~ ^2 ]]; then
    echo -e "$PASS CA endpoint: $CA_URL (HTTP $CA_HTTP)"
  else
    echo -e "$FAIL CA endpoint unreachable: $CA_URL (HTTP $CA_HTTP)"
    ((FINDINGS++))
  fi

  # Check CRL endpoint
  CRL_HTTP=$(curl -sk -o /tmp/vault-crl-$$.der -w "%{http_code}" --max-time 5 "$CRL_URL" 2>/dev/null || echo "000")
  if [[ "$CRL_HTTP" =~ ^2 ]]; then
    # Verify CRL is a valid DER-encoded CRL
    if openssl crl -inform DER -in /tmp/vault-crl-$$.der -noout 2>/dev/null; then
      NEXT_UPDATE=$(openssl crl -inform DER -in /tmp/vault-crl-$$.der -noout -nextupdate 2>/dev/null | cut -d= -f2 || echo "unknown")
      echo -e "$PASS CRL endpoint: $CRL_URL (valid, next update: $NEXT_UPDATE)"
    else
      # Try PEM format
      if openssl crl -inform PEM -in /tmp/vault-crl-$$.der -noout 2>/dev/null; then
        echo -e "$PASS CRL endpoint: $CRL_URL (PEM format, valid)"
      else
        echo -e "$WARN CRL endpoint returned non-standard format"
      fi
    fi
  else
    echo -e "$FAIL CRL endpoint unreachable: $CRL_URL (HTTP $CRL_HTTP)"
    ((FINDINGS++))
  fi
  rm -f /tmp/vault-crl-$$.der

  # Check from enclave client hosts (if specified)
  if [ -n "${TEST_HOSTS:-}" ]; then
    echo ""
    echo "Testing CRL reachability from client hosts:"
    for host in $TEST_HOSTS; do
      CRL_REACHABLE=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$host" \
        "curl -sk -o /dev/null -w '%{http_code}' '$CRL_URL'" 2>/dev/null || echo "ssh_failed")
      if [[ "$CRL_REACHABLE" =~ ^2 ]]; then
        echo -e "$PASS  $host: CRL accessible (HTTP $CRL_REACHABLE)"
      else
        echo -e "$FAIL  $host: CRL NOT accessible (HTTP $CRL_REACHABLE)"
        ((FINDINGS++))
      fi
    done
  fi
  echo ""
done

echo "=== Summary ==="
echo "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
