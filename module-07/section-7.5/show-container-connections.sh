#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'

CONTAINER="${1:-}"
usage() { echo "Usage: $0 <container-name-or-id>"; exit 1; }
[ -z "$CONTAINER" ] && usage

command -v nsenter &>/dev/null || { echo -e "${RED}[ERROR]${NC} nsenter not found"; exit 1; }
[ "$(id -u)" -ne 0 ] && { echo -e "${RED}[ERROR]${NC} Must run as root"; exit 1; }

# Get container PID
PID=$(docker inspect "$CONTAINER" --format '{{.State.Pid}}' 2>/dev/null || echo "0")
[ "$PID" = "0" ] || [ -z "$PID" ] && { echo -e "${RED}[ERROR]${NC} Container not running: $CONTAINER"; exit 1; }

NAME=$(docker inspect "$CONTAINER" --format '{{.Name}}' | sed 's|^/||')
IMAGE=$(docker inspect "$CONTAINER" --format '{{.Config.Image}}')

echo "=== Active Connections: $NAME ==="
echo "Image: $IMAGE | PID: $PID | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

echo "--- Network Interfaces ---"
nsenter -t "$PID" -n ip addr show 2>/dev/null || true

echo ""
echo "--- Routing Table ---"
nsenter -t "$PID" -n ip route show 2>/dev/null || true

echo ""
echo "--- Active Connections (ss) ---"
nsenter -t "$PID" -n ss -tulnp 2>/dev/null || \
nsenter -t "$PID" -n netstat -tulnp 2>/dev/null || echo "ss/netstat not available in container"

echo ""
echo "--- Established Connections ---"
nsenter -t "$PID" -n ss -tn state established 2>/dev/null | \
  awk 'NR>1 {print $4, "→", $5}' | \
  grep -v "^$" || echo "No established connections"

echo ""
echo "--- DNS Configuration ---"
nsenter -t "$PID" -m cat /etc/resolv.conf 2>/dev/null || echo "Cannot read resolv.conf"

echo ""
echo "--- /etc/hosts ---"
nsenter -t "$PID" -m cat /etc/hosts 2>/dev/null | grep -v "^#\|^$" | head -20 || true
