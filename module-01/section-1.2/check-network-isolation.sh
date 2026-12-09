#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FINDINGS=0
REPORT="network-isolation-$(hostname)-$(date +%Y%m%d).txt"

log() { echo -e "$1" | tee -a "$REPORT"; }

log "=== Network Isolation Verification ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Check 1: Default route
log "--- Check 1: Default Route ---"
if ip route show default | grep -q .; then
  log "$FAIL Default route exists — potential path to external networks:"
  ip route show default | tee -a "$REPORT"
  ((FINDINGS++))
else
  log "$PASS No default route configured"
fi

# Check 2: External DNS resolution
log ""
log "--- Check 2: External DNS Resolution ---"
EXTERNAL_DOMAINS=("google.com" "microsoft.com" "amazon.com")
DNS_REACHABLE=0
for domain in "${EXTERNAL_DOMAINS[@]}"; do
  if host -W 3 "$domain" &>/dev/null 2>&1; then
    log "$FAIL External domain resolved: $domain"
    ((DNS_REACHABLE++))
  fi
done
if [ "$DNS_REACHABLE" -gt 0 ]; then
  ((FINDINGS++))
else
  log "$PASS External domains not resolvable"
fi

# Check 3: TCP connectivity to external IPs
log ""
log "--- Check 3: TCP Connectivity to External IPs ---"
EXTERNAL_IPS=("8.8.8.8:53" "1.1.1.1:53" "52.86.0.0:443")
TCP_REACHABLE=0
for target in "${EXTERNAL_IPS[@]}"; do
  host="${target%:*}"; port="${target#*:}"
  if timeout 3 bash -c ">/dev/tcp/$host/$port" 2>/dev/null; then
    log "$FAIL TCP connection succeeded to external target: $host:$port"
    ((TCP_REACHABLE++))
  fi
done
if [ "$TCP_REACHABLE" -gt 0 ]; then
  ((FINDINGS++))
else
  log "$PASS No TCP connectivity to external IPs"
fi

# Check 4: ICMP to external
log ""
log "--- Check 4: ICMP to External IPs ---"
if ping -c 1 -W 2 8.8.8.8 &>/dev/null 2>&1; then
  log "$FAIL ICMP reachability to 8.8.8.8 — network is NOT isolated"
  ((FINDINGS++))
else
  log "$PASS External IPs not reachable via ICMP"
fi

# Check 5: Management/workload subnet segmentation
log ""
log "--- Check 5: Network Segmentation (Management vs Workload) ---"
MGMT_SUBNETS=("10.0.0.0/24" "192.168.100.0/24")
WORKLOAD_SUBNETS=("10.0.1.0/24" "192.168.200.0/24")
log "$WARN Manual verification required: confirm firewall rules between subnets"
log "      Expected: management → workload on specific ports only, no return path for all traffic"
ROUTE_TABLE=$(ip route show | grep -v "proto kernel\|lo\|default" || true)
if [ -n "$ROUTE_TABLE" ]; then
  log "Current routes:"
  echo "$ROUTE_TABLE" | tee -a "$REPORT"
fi

# Check 6: iptables/nftables rules present
log ""
log "--- Check 6: Firewall Rules Active ---"
if command -v iptables &>/dev/null; then
  RULE_COUNT=$(iptables -L 2>/dev/null | grep -c "^ACCEPT\|^DROP\|^REJECT" || true)
  if [ "$RULE_COUNT" -gt 2 ]; then
    log "$PASS iptables active with $RULE_COUNT rules"
  else
    log "$WARN iptables has minimal rules ($RULE_COUNT) — verify firewall policy"
  fi
elif command -v nft &>/dev/null; then
  NFT_RULES=$(nft list ruleset 2>/dev/null | wc -l || true)
  if [ "$NFT_RULES" -gt 5 ]; then
    log "$PASS nftables active with rules"
  else
    log "$WARN nftables ruleset minimal — verify firewall policy"
  fi
else
  log "$WARN No iptables or nftables found"
fi

log ""
log "=== Summary ==="
log "Findings: $FINDINGS"
if [ "$FINDINGS" -eq 0 ]; then
  log "$PASS Host network isolation verified"
  exit 0
else
  log "$FAIL $FINDINGS isolation issue(s) detected — review required"
  log "Report saved: $REPORT"
  exit 1
fi
