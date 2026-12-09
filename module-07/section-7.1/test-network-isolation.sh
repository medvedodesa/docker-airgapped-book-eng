#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FINDINGS=0

echo "=== Docker Network Connectivity Test ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || { echo -e "${RED}[ERROR]${NC} Docker unavailable"; exit 1; }

NETWORKS=$(docker network ls --format '{{.Name}}' | grep -v "^bridge$\|^host$\|^none$")

echo "--- Per-Network Isolation Check ---"
while IFS= read -r net; do
  [ -z "$net" ] && continue

  IS_INTERNAL=$(docker network inspect "$net" --format '{{.Internal}}' 2>/dev/null || echo "false")
  SUBNET=$(docker network inspect "$net" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || echo "none")
  CONTAINERS=$(docker network inspect "$net" --format '{{len .Containers}}' 2>/dev/null || echo "0")

  if [ "$IS_INTERNAL" = "true" ]; then
    echo -e "$PASS $net: internal=true, subnet=$SUBNET, containers=$CONTAINERS"
  else
    echo -e "$WARN $net: internal=false — containers can reach host network (subnet=$SUBNET)"
  fi
done <<< "$NETWORKS"

echo ""
echo "--- Cross-Network Connectivity Matrix ---"
# Test: containers on different non-connected networks should not reach each other
CONTAINERS=$(docker ps --format '{{.Names}}')
CONTAINER_ARRAY=()
while IFS= read -r c; do [ -n "$c" ] && CONTAINER_ARRAY+=("$c"); done <<< "$CONTAINERS"

if [ "${#CONTAINER_ARRAY[@]}" -lt 2 ]; then
  echo -e "$WARN Fewer than 2 containers running — skipping cross-container connectivity test"
else
  for i in "${!CONTAINER_ARRAY[@]}"; do
    for j in "${!CONTAINER_ARRAY[@]}"; do
      [ "$i" -ge "$j" ] && continue
      C1="${CONTAINER_ARRAY[$i]}"; C2="${CONTAINER_ARRAY[$j]}"

      # Get IPs of C2
      C2_IP=$(docker inspect "$C2" --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' 2>/dev/null | head -1 || echo "")
      [ -z "$C2_IP" ] && continue

      # Get networks of each
      C1_NETS=$(docker inspect "$C1" --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null || echo "")
      C2_NETS=$(docker inspect "$C2" --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' 2>/dev/null || echo "")

      # Check if they share a network
      SHARED=0
      for n in $C1_NETS; do
        echo "$C2_NETS" | grep -qw "$n" && SHARED=1
      done

      # Try ping from C1 to C2
      PING_RESULT=$(docker exec "$C1" ping -c 1 -W 2 "$C2_IP" 2>/dev/null | \
        grep -c "1 received\|1 packets received" || echo "0")

      if [ "$SHARED" -eq 1 ]; then
        [ "$PING_RESULT" -gt 0 ] && echo -e "$PASS $C1 → $C2 ($C2_IP): reachable [shared network — expected]" || \
          echo -e "$WARN $C1 → $C2 ($C2_IP): unreachable [shared network — unexpected]"
      else
        [ "$PING_RESULT" -gt 0 ] && {
          echo -e "$FAIL $C1 → $C2 ($C2_IP): reachable [no shared network — ISOLATION BREACH]"
          ((FINDINGS++))
        } || echo -e "$PASS $C1 → $C2 ($C2_IP): unreachable [no shared network — correct]"
      fi
    done
  done
fi

echo ""
echo "=== Summary ==="
echo "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
