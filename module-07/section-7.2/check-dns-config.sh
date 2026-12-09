#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FINDINGS=0
INTERNAL_DOMAIN="${INTERNAL_DOMAIN:-internal}"

echo "=== Docker DNS Configuration Diagnostics ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Check 1: /etc/resolv.conf
echo "--- Check 1: /etc/resolv.conf ---"
if [ -f /etc/resolv.conf ]; then
  NAMESERVERS=$(grep "^nameserver" /etc/resolv.conf | awk '{print $2}')
  SEARCH=$(grep "^search\|^domain" /etc/resolv.conf | head -1 || echo "none")
  echo "Nameservers: $(echo "$NAMESERVERS" | tr '\n' ' ')"
  echo "Search: $SEARCH"

  PUBLIC_DNS=("8.8.8.8" "8.8.4.4" "1.1.1.1" "9.9.9.9")
  for ns in $NAMESERVERS; do
    IS_PUBLIC=0
    for pub in "${PUBLIC_DNS[@]}"; do [ "$ns" = "$pub" ] && IS_PUBLIC=1; done
    if [ "$IS_PUBLIC" -eq 1 ]; then
      echo -e "$FAIL Public DNS server in resolv.conf: $ns — should use internal resolver in air-gap"
      ((FINDINGS++))
    else
      echo -e "$PASS Nameserver: $ns (not a known public resolver)"
    fi
  done
else
  echo -e "$WARN /etc/resolv.conf not found"
fi

# Check 2: daemon.json DNS settings
echo ""
echo "--- Check 2: daemon.json DNS Configuration ---"
DAEMON_JSON="/etc/docker/daemon.json"
if [ -f "$DAEMON_JSON" ]; then
  DNS_LIST=$(python3 -c "
import json
d=json.load(open('$DAEMON_JSON'))
print('\n'.join(d.get('dns', [])))
" 2>/dev/null || echo "")
  DNS_SEARCH=$(python3 -c "
import json
d=json.load(open('$DAEMON_JSON'))
print(' '.join(d.get('dns-search', [])))
" 2>/dev/null || echo "")

  if [ -n "$DNS_LIST" ]; then
    echo "Daemon DNS: $(echo "$DNS_LIST" | tr '\n' ' ')"
    while IFS= read -r dns; do
      [ -z "$dns" ] && continue
      echo -e "$PASS daemon.json dns: $dns"
    done <<< "$DNS_LIST"
  else
    echo -e "$WARN daemon.json: no explicit DNS configured — containers inherit host resolv.conf"
  fi
  [ -n "$DNS_SEARCH" ] && echo "DNS search: $DNS_SEARCH"
else
  echo -e "$WARN daemon.json not found"
fi

# Check 3: DNS resolution for internal services
echo ""
echo "--- Check 3: Internal DNS Resolution ---"
INTERNAL_HOSTS=("harbor.internal" "vault.internal" "gitlab.internal")
for host in "${INTERNAL_HOSTS[@]}"; do
  if getent hosts "$host" &>/dev/null 2>&1; then
    IP=$(getent hosts "$host" | awk '{print $1}')
    echo -e "$PASS $host resolves to $IP"
  else
    echo -e "$WARN $host: does not resolve — add to /etc/hosts or internal DNS"
  fi
done

# Check 4: External DNS blocked
echo ""
echo "--- Check 4: External DNS Blocked ---"
if host -W 3 "google.com" &>/dev/null 2>&1; then
  echo -e "$FAIL External DNS resolution works (google.com resolved) — should be blocked in air-gap"
  ((FINDINGS++))
else
  echo -e "$PASS External DNS resolution blocked"
fi

# Check 5: Container DNS test
echo ""
echo "--- Check 5: Container DNS Resolution ---"
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  CONTAINER_DNS=$(docker run --rm --pull never alpine:latest \
    sh -c 'cat /etc/resolv.conf' 2>/dev/null || echo "unavailable")
  if [ "$CONTAINER_DNS" != "unavailable" ]; then
    echo "Container resolv.conf:"
    echo "$CONTAINER_DNS" | sed 's/^/  /'
  fi
fi

echo ""
echo "=== Summary ==="
echo "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
