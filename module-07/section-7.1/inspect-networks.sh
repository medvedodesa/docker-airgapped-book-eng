#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

echo "=== Docker Network Inventory ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || {
  echo -e "${RED}[ERROR]${NC} Docker not available"; exit 1
}

printf "%-25s %-12s %-20s %-10s %-s\n" "NAME" "DRIVER" "SUBNET" "INTERNAL" "CONTAINERS"
printf "%-25s %-12s %-20s %-10s %-s\n" "----" "------" "------" "--------" "----------"

docker network ls --format '{{.ID}}' | while read -r net_id; do
  NET=$(docker network inspect "$net_id" 2>/dev/null || echo "{}")

  NAME=$(echo "$NET" | python3 -c "import json,sys; n=json.load(sys.stdin); print(n[0].get('Name',''))" 2>/dev/null || echo "")
  DRIVER=$(echo "$NET" | python3 -c "import json,sys; n=json.load(sys.stdin); print(n[0].get('Driver',''))" 2>/dev/null || echo "")
  INTERNAL=$(echo "$NET" | python3 -c "import json,sys; n=json.load(sys.stdin); print(n[0].get('Internal',False))" 2>/dev/null || echo "false")
  SUBNET=$(echo "$NET" | python3 -c "
import json,sys
n=json.load(sys.stdin)
configs=n[0].get('IPAM',{}).get('Config',[])
print(configs[0].get('Subnet','none') if configs else 'none')
" 2>/dev/null || echo "none")

  CONTAINERS=$(echo "$NET" | python3 -c "
import json,sys
n=json.load(sys.stdin)
containers=n[0].get('Containers',{})
names=[v.get('Name','?') for v in containers.values()]
print(','.join(names) if names else '-')
" 2>/dev/null || echo "-")

  printf "%-25s %-12s %-20s %-10s %-s\n" \
    "${NAME:0:25}" "$DRIVER" "$SUBNET" "$INTERNAL" "$CONTAINERS"
done

echo ""
echo "--- Network Details ---"
docker network ls --format '{{.ID}} {{.Name}}' | while read -r net_id net_name; do
  OPTIONS=$(docker network inspect "$net_id" --format '{{.Options}}' 2>/dev/null || echo "")
  [ -n "$OPTIONS" ] && [ "$OPTIONS" != "map[]" ] && echo "  $net_name options: $OPTIONS"
done

echo ""
echo -e "${YELLOW}[CHECK]${NC} Networks without 'internal: true' can reach the host network stack."
echo "       For air-gapped enclaves: production workload networks should be internal=true."
