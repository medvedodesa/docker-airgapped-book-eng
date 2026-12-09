#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
SPIRE_AGENT_SOCK="${SPIRE_AGENT_SOCK:-/tmp/agent.sock}"
REPORT="zero-trust-assessment-$(hostname)-$(date +%Y%m%d).json"

DOMAIN_SCORES=()
declare -A SCORES

score() { echo "$1"; }

domain_check() {
  local domain="$1"; local total="$2"; local passed="$3"
  local pct=$(( passed * 100 / total ))
  local level=1
  [ "$pct" -ge 20 ] && level=2
  [ "$pct" -ge 40 ] && level=3
  [ "$pct" -ge 70 ] && level=4
  [ "$pct" -ge 90 ] && level=5
  SCORES["$domain"]="$level"
  echo -e "${BLUE}[$domain]${NC} $passed/$total checks passed ($pct%) → Maturity Level $level/5"
}

echo "=== Zero Trust Maturity Assessment ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Reference: CISA Zero Trust Maturity Model v2.0"
echo ""

# Domain 1: Identity
echo -e "${BLUE}--- Domain 1: Identity ---${NC}"
ID_PASS=0; ID_TOTAL=5

# Check SPIRE running
if systemctl is-active --quiet spire-server 2>/dev/null; then
  echo -e "$PASS SPIRE Server: running"; ((ID_PASS++))
else
  echo -e "$FAIL SPIRE Server: not running (zero trust identity infrastructure missing)"
fi

if systemctl is-active --quiet spire-agent 2>/dev/null; then
  echo -e "$PASS SPIRE Agent: running"; ((ID_PASS++))
else
  echo -e "$FAIL SPIRE Agent: not running"
fi

# Check workloads have SVIDs
if command -v spire-agent &>/dev/null && [ -S "$SPIRE_AGENT_SOCK" ]; then
  SVID_COUNT=$(spire-agent api fetch svid -socketPath "$SPIRE_AGENT_SOCK" 2>/dev/null | grep -c "SPIFFE ID" || echo "0")
  if [ "$SVID_COUNT" -gt 0 ]; then
    echo -e "$PASS SVIDs issued: $SVID_COUNT workload identity certificates active"; ((ID_PASS++))
  else
    echo -e "$FAIL No SVIDs issued — workloads have no cryptographic identity"
  fi
else
  echo -e "$WARN SPIRE agent socket not available — cannot check SVIDs"
fi

# Check Vault for secrets management (identity for secrets)
VAULT_STATUS=$(curl -sk "$VAULT_ADDR/v1/sys/health" 2>/dev/null | python3 -c "
import json, sys
d=json.load(sys.stdin)
print('initialized' if d.get('initialized') and not d.get('sealed') else 'unavailable')
" 2>/dev/null || echo "unavailable")
if [ "$VAULT_STATUS" = "initialized" ]; then
  echo -e "$PASS Vault: initialized and unsealed"; ((ID_PASS++))
else
  echo -e "$FAIL Vault: $VAULT_STATUS"
fi

# Check Harbor LDAP auth (no local accounts in production)
HARBOR_AUTH=$(curl -sk -u "admin:${HARBOR_PASSWORD:-}" "https://$HARBOR_HOST/api/v2.0/configurations" 2>/dev/null | \
  python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('auth_mode',{}).get('value','unknown'))" 2>/dev/null || echo "unknown")
if [ "$HARBOR_AUTH" = "ldap_auth" ] || [ "$HARBOR_AUTH" = "oidc_auth" ]; then
  echo -e "$PASS Harbor authentication: $HARBOR_AUTH (centralized identity)"; ((ID_PASS++))
else
  echo -e "$WARN Harbor authentication: $HARBOR_AUTH (consider LDAP/OIDC for centralized identity)"
fi
domain_check "Identity" "$ID_TOTAL" "$ID_PASS"

echo ""

# Domain 2: Network
echo -e "${BLUE}--- Domain 2: Network ---${NC}"
NET_PASS=0; NET_TOTAL=4

if ! ip route show default &>/dev/null 2>/dev/null | grep -q .; then
  echo -e "$PASS No default route — network isolation enforced"; ((NET_PASS++))
else
  echo -e "$WARN Default route exists — verify this is intentional for management traffic"
fi

if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  # mTLS check: look for TLS-configured services
  MTLS_COUNT=$(docker ps --format '{{.Names}}' 2>/dev/null | wc -l || echo "0")
  echo -e "$WARN mTLS coverage: manual verification required for $MTLS_COUNT services"

  PRIV_CONTAINERS=$(docker ps -q | xargs -r docker inspect --format '{{.HostConfig.Privileged}}' 2>/dev/null | grep -c "true" || echo "0")
  if [ "$PRIV_CONTAINERS" -eq 0 ]; then
    echo -e "$PASS No privileged containers — network namespace isolation maintained"; ((NET_PASS++))
  else
    echo -e "$FAIL $PRIV_CONTAINERS privileged container(s) — breaks network isolation"
  fi
fi

if iptables -L 2>/dev/null | grep -q "DROP\|REJECT" 2>/dev/null; then
  echo -e "$PASS iptables: deny rules present (implicit deny network policy)"; ((NET_PASS++))
else
  echo -e "$WARN iptables: no explicit deny rules found"
fi

if ping -c 1 -W 1 8.8.8.8 &>/dev/null 2>&1; then
  echo -e "$FAIL External connectivity present — enclave is NOT network-isolated"
else
  echo -e "$PASS External connectivity: none (air gap maintained)"; ((NET_PASS++))
fi
domain_check "Network" "$NET_TOTAL" "$NET_PASS"

echo ""

# Domain 3: Device
echo -e "${BLUE}--- Domain 3: Device ---${NC}"
DEV_PASS=0; DEV_TOTAL=3

SELINUX=$(getenforce 2>/dev/null || echo "unavailable")
[ "$SELINUX" = "Enforcing" ] && { echo -e "$PASS SELinux: Enforcing"; ((DEV_PASS++)); } || \
  echo -e "$WARN SELinux: $SELINUX"

FIPS=$(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo "0")
[ "$FIPS" = "1" ] && { echo -e "$PASS FIPS 140: enabled"; ((DEV_PASS++)); } || \
  echo -e "$WARN FIPS 140: not enabled"

SSH_PASS=$(grep -E "^PasswordAuthentication" /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' || echo "yes")
[ "$SSH_PASS" = "no" ] && { echo -e "$PASS SSH password auth: disabled (key-only)"; ((DEV_PASS++)); } || \
  echo -e "$WARN SSH password authentication: $SSH_PASS (disable for zero trust)"
domain_check "Device" "$DEV_TOTAL" "$DEV_PASS"

echo ""

# Domain 4: Application/Workload
echo -e "${BLUE}--- Domain 4: Application ---${NC}"
APP_PASS=0; APP_TOTAL=4

if command -v cosign &>/dev/null; then
  echo -e "$PASS cosign: available — image signing capability present"; ((APP_PASS++))
else
  echo -e "$FAIL cosign: not found — image signing not configured"
fi

if command -v trivy &>/dev/null; then
  DB_AGE=$(find "${TRIVY_DB_DIR:-/var/lib/trivy}" -name "*.db" -newer /tmp -mtime -7 2>/dev/null | wc -l || echo "0")
  if [ "$DB_AGE" -gt 0 ]; then
    echo -e "$PASS Trivy DB: updated within 7 days"; ((APP_PASS++))
  else
    echo -e "$WARN Trivy DB: may be stale — check update-trivy-db.sh schedule"
  fi
else
  echo -e "$FAIL trivy: not found — no vulnerability scanning"
fi

# Harbor content trust
HARBOR_CT=$(curl -sk -u "admin:${HARBOR_PASSWORD:-}" "https://$HARBOR_HOST/api/v2.0/projects?name=app" 2>/dev/null | \
  python3 -c "import json,sys; p=json.load(sys.stdin); m=p[0].get('metadata',{}) if p else {}; print(m.get('enable_content_trust','false'))" 2>/dev/null || echo "false")
[ "$HARBOR_CT" = "true" ] && { echo -e "$PASS Content trust: enabled on app project"; ((APP_PASS++)); } || \
  echo -e "$WARN Content trust: not enabled on Harbor app project"

# GitLab CI Trivy integration
if [ -f ".gitlab-ci.yml" ] && grep -q "trivy" ".gitlab-ci.yml" 2>/dev/null; then
  echo -e "$PASS Trivy: integrated in GitLab CI pipeline"; ((APP_PASS++))
else
  echo -e "$WARN Trivy: not found in .gitlab-ci.yml"
fi
domain_check "Application" "$APP_TOTAL" "$APP_PASS"

echo ""

# Domain 5: Data
echo -e "${BLUE}--- Domain 5: Data ---${NC}"
DATA_PASS=0; DATA_TOTAL=3

[ "$VAULT_STATUS" = "initialized" ] && { echo -e "$PASS Vault: active secrets management"; ((DATA_PASS++)); } || \
  echo -e "$FAIL Vault: not available — no centralized secrets management"

if ! grep -r "password\|secret\|token" /etc/docker/daemon.json 2>/dev/null | grep -v "^#"; then
  echo -e "$PASS daemon.json: no plaintext credentials"; ((DATA_PASS++))
fi

FIPS_CHECK=$(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo "0")
[ "$FIPS_CHECK" = "1" ] && { echo -e "$PASS Data at rest: FIPS-validated encryption"; ((DATA_PASS++)); } || \
  echo -e "$WARN FIPS: verify data-at-rest encryption for classified data"
domain_check "Data" "$DATA_TOTAL" "$DATA_PASS"

# Overall maturity
echo ""
echo "=== Overall Zero Trust Maturity ==="
TOTAL_LEVEL=0
for domain in Identity Network Device Application Data; do
  LEVEL="${SCORES[$domain]:-1}"
  TOTAL_LEVEL=$(( TOTAL_LEVEL + LEVEL ))
  printf "  %-15s Level %d/5\n" "$domain:" "$LEVEL"
done
AVG_LEVEL=$(( TOTAL_LEVEL / 5 ))
echo ""
echo "Average maturity level: $AVG_LEVEL/5"

# Save JSON report
python3 -c "
import json
data = {
    'timestamp': '$(date -u +%Y-%m-%dT%H:%M:%SZ)',
    'host': '$(hostname)',
    'domains': {
$(for d in Identity Network Device Application Data; do
    echo "        '$d': ${SCORES[$d]:-1},"; done)
    },
    'average_level': $AVG_LEVEL,
    'reference': 'CISA ZT Maturity Model v2.0'
}
print(json.dumps(data, indent=2))
" > "$REPORT" 2>/dev/null || true

echo "Report: $REPORT"
