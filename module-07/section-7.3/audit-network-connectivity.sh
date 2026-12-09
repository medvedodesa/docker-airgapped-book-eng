#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT="network-connectivity-audit-$(date +%Y%m%d).csv"
FINDINGS=0

echo "=== Container Network Connectivity Matrix ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || { echo -e "${RED}[ERROR]${NC} Docker unavailable"; exit 1; }

# Write CSV header
echo "source,destination,dest_ip,can_connect,shared_network,expected,finding" > "$REPORT"

# Build container list with their networks and IPs
declare -A CONTAINER_IPS
declare -A CONTAINER_NETS

mapfile -t CONTAINERS < <(docker ps --format '{{.Names}}')

if [ "${#CONTAINERS[@]}" -lt 2 ]; then
  echo -e "$WARN Less than 2 containers running — matrix test requires at least 2"
  exit 0
fi

for c in "${CONTAINERS[@]}"; do
  IP=$(docker inspect "$c" --format \
    '{{range $k,$v := .NetworkSettings.Networks}}{{$v.IPAddress}} {{end}}' 2>/dev/null | \
    awk '{print $1}' || echo "")
  NETS=$(docker inspect "$c" --format \
    '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null || echo "")
  CONTAINER_IPS["$c"]="$IP"
  CONTAINER_NETS["$c"]="$NETS"
done

printf "%-20s %-20s %-16s %-12s %-s\n" "SOURCE" "DEST" "DEST_IP" "CONNECTED" "STATUS"
printf "%-20s %-20s %-16s %-12s %-s\n" "------" "----" "-------" "---------" "------"

for src in "${CONTAINERS[@]}"; do
  for dst in "${CONTAINERS[@]}"; do
    [ "$src" = "$dst" ] && continue
    DST_IP="${CONTAINER_IPS[$dst]:-}"
    [ -z "$DST_IP" ] && continue

    # Check if they share a network
    SHARED=0
    for net in ${CONTAINER_NETS[$src]}; do
      echo "${CONTAINER_NETS[$dst]:-}" | grep -qw "$net" && SHARED=1 && break
    done

    # Try TCP ping (more reliable than ICMP in containers)
    CONNECTED=$(docker exec "$src" \
      sh -c "timeout 2 sh -c 'echo >/dev/tcp/$DST_IP/80' 2>/dev/null && echo yes || \
             ping -c 1 -W 2 $DST_IP 2>/dev/null | grep -c '1 received' || echo no" \
      2>/dev/null || echo "no")
    [ "$CONNECTED" = "1" ] && CONNECTED="yes"

    STATUS="OK"
    if [ "$SHARED" -eq 1 ] && [ "$CONNECTED" = "yes" ]; then
      STATUS="SHARED_CONNECTED_EXPECTED"
    elif [ "$SHARED" -eq 0 ] && [ "$CONNECTED" = "yes" ]; then
      STATUS="ISOLATION_BREACH"
      ((FINDINGS++))
    elif [ "$SHARED" -eq 1 ] && [ "$CONNECTED" != "yes" ]; then
      STATUS="SHARED_NOT_REACHABLE_WARN"
    else
      STATUS="ISOLATED_CORRECT"
    fi

    COLOR="$PASS"
    [ "$STATUS" = "ISOLATION_BREACH" ] && COLOR="$FAIL"
    [ "$STATUS" = "SHARED_NOT_REACHABLE_WARN" ] && COLOR="$WARN"

    printf "%-20s %-20s %-16s %-12s " \
      "${src:0:20}" "${dst:0:20}" "$DST_IP" "$CONNECTED"
    echo -e "$COLOR $STATUS"

    echo "${src},${dst},${DST_IP},${CONNECTED},${SHARED},expected,$STATUS" >> "$REPORT"
  done
done

echo ""
echo "=== Summary ==="
echo "Report: $REPORT | Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
