#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

REPORT_DIR="${REPORT_DIR:-/var/log/ssp}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-text}"  # text or json

mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/ssp-inventory-$(date +%Y%m%d).txt"
JSON_REPORT="$REPORT_DIR/ssp-inventory-$(date +%Y%m%d).json"

log() { echo -e "$1" | tee -a "$REPORT"; }

{
  echo "╔══════════════════════════════════════════════════════════╗"
  echo "║       SSP Component Inventory — $(date +%Y-%m-%d)            ║"
  echo "╚══════════════════════════════════════════════════════════╝"
  echo "Host:       $(hostname -f 2>/dev/null || hostname)"
  echo "Generated:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Purpose:    System Security Plan (SSP) component documentation"
} | tee "$REPORT"

# Collect data for JSON output
INVENTORY_DATA=()

# SECTION 1: OS and Kernel
log ""
log "═══ 1. Operating System ==="
OS_INFO=$(cat /etc/os-release 2>/dev/null | grep PRETTY_NAME | cut -d= -f2 | tr -d '"' || uname -s)
KERNEL=$(uname -r)
ARCH=$(uname -m)
log "OS:     $OS_INFO"
log "Kernel: $KERNEL"
log "Arch:   $ARCH"
FIPS=$(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo "N/A")
log "FIPS:   $FIPS"

# SECTION 2: Running Containers
log ""
log "═══ 2. Running Containers ==="
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  printf "%-30s %-50s %-20s\n" "CONTAINER" "IMAGE" "STATUS" | tee -a "$REPORT"
  printf "%-30s %-50s %-20s\n" "---------" "-----" "------" | tee -a "$REPORT"
  docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null | \
    while IFS=$'\t' read -r name image status; do
      printf "%-30s %-50s %-20s\n" "${name:0:30}" "${image:0:50}" "${status:0:20}" | tee -a "$REPORT"
    done
  CONTAINER_COUNT=$(docker ps -q 2>/dev/null | wc -l)
  log ""
  log "Total running containers: $CONTAINER_COUNT"
else
  log "Docker not available"
fi

# SECTION 3: Installed Versions
log ""
log "═══ 3. Key Component Versions ==="
declare -A VERSIONS
VERSIONS["docker"]=$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo "not installed")
VERSIONS["containerd"]=$(containerd --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || echo "not installed")
VERSIONS["vault"]=$(vault version 2>/dev/null | awk '{print $2}' || echo "not installed")
VERSIONS["trivy"]=$(trivy --version 2>/dev/null | grep Version | awk '{print $2}' || echo "not installed")
VERSIONS["cosign"]=$(cosign version 2>/dev/null | grep GitVersion | awk '{print $2}' || echo "not installed")
VERSIONS["gitlab-runner"]=$(gitlab-runner --version 2>/dev/null | grep Version | awk '{print $2}' || echo "not installed")

printf "%-20s %-30s\n" "COMPONENT" "VERSION" | tee -a "$REPORT"
printf "%-20s %-30s\n" "---------" "-------" | tee -a "$REPORT"
for comp in "${!VERSIONS[@]}"; do
  printf "%-20s %-30s\n" "$comp" "${VERSIONS[$comp]}" | tee -a "$REPORT"
done

# SECTION 4: Network Interfaces and Subnets
log ""
log "═══ 4. Network Interfaces ==="
ip addr show 2>/dev/null | grep -E "^[0-9]+:|inet " | \
  awk '
    /^[0-9]+:/ {iface=$2; gsub(":","",$2)}
    /inet / {printf "%-15s %s\n", iface, $2}
  ' | tee -a "$REPORT"

log ""
log "Docker Networks:"
docker network ls --format '{{.Name}}\t{{.Driver}}' 2>/dev/null | \
  while IFS=$'\t' read -r name driver; do
    SUBNET=$(docker network inspect "$name" --format \
      '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || echo "N/A")
    INTERNAL=$(docker network inspect "$name" --format '{{.Internal}}' 2>/dev/null || echo "false")
    printf "  %-25s %-12s %-20s internal=%s\n" "$name" "$driver" "$SUBNET" "$INTERNAL"
  done | tee -a "$REPORT"

# SECTION 5: Harbor Projects (registry inventory)
log ""
log "═══ 5. Harbor Registry Contents ==="
if [ -n "$HARBOR_PASSWORD" ]; then
  curl -sk -u "$HARBOR_USER:$HARBOR_PASSWORD" \
    "https://$HARBOR_HOST/api/v2.0/projects?page_size=100" 2>/dev/null | \
    python3 -c "
import json,sys
projects=json.load(sys.stdin)
print(f'  Projects: {len(projects)}')
for p in projects:
    print(f'  {p[\"name\"]:30s} repos={p.get(\"repo_count\",0):5d}  public={p.get(\"public\",False)}')
" 2>/dev/null | tee -a "$REPORT" || log "  Harbor unreachable"
else
  log "  Set HARBOR_PASSWORD to include Harbor registry inventory"
fi

# SECTION 6: Service Endpoints (for boundary diagram)
log ""
log "═══ 6. Listening Service Endpoints ==="
ss -tlnp 2>/dev/null | awk 'NR>1 {print $4, $6}' | \
  grep -v "127\.\|::1\|fd00\|::ffff:127" | \
  sort -u | head -30 | tee -a "$REPORT"

# Generate JSON for machine-readable SSP documentation
python3 << PYEOF > "$JSON_REPORT" 2>/dev/null || true
import json, subprocess, datetime

inventory = {
    "generated_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
    "host": "$(hostname -f 2>/dev/null || hostname)",
    "os": "$OS_INFO",
    "kernel": "$KERNEL",
    "fips_enabled": "$FIPS",
    "components": {$(for comp in "${!VERSIONS[@]}"; do echo "\"$comp\": \"${VERSIONS[$comp]}\","; done)},
    "purpose": "SSP CM-8 Component Inventory"
}
print(json.dumps(inventory, indent=2))
PYEOF

log ""
log "═══ Report Files ==="
log "Text:  $REPORT"
log "JSON:  $JSON_REPORT"
log "Retain: Include in SSP documentation, update on each authorized change (CM-3)"
