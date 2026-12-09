#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

DAEMON_JSON="${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
FINDINGS=0

log() { echo -e "$1"; }

cidr_to_range() {
  # Returns the base network address for comparison
  echo "$1" | cut -d/ -f1
}

overlap_check() {
  local docker_cidr="$1"
  local route_table="$2"
  local base_ip; base_ip=$(echo "$docker_cidr" | cut -d/ -f1)
  local prefix; prefix=$(echo "$docker_cidr" | cut -d/ -f2)

  # Simple prefix-based comparison: check if any route's network overlaps
  local base_a b c d; IFS=. read -r a b c d <<< "$base_ip"

  while IFS= read -r route; do
    local rnet; rnet=$(echo "$route" | awk '{print $1}' | cut -d/ -f1)
    [ -z "$rnet" ] || [ "$rnet" = "default" ] && continue
    local ra rb rc rd; IFS=. read -r ra rb rc rd <<< "$rnet" 2>/dev/null || continue

    # Check /16 overlap for 172.x.x.x ranges
    if [ "$a" = "$ra" ] && [ "$b" = "$rb" ] 2>/dev/null; then
      echo "$route"
    fi
  done <<< "$route_table"
}

log "=== Docker IP Conflict Check ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Get current routing table (non-Docker routes)
ROUTE_TABLE=$(ip route show | grep -v "docker\|br-\|veth" || true)

# Check default Docker bridge
log "--- Check 1: Default Docker Bridge (172.17.0.0/16) ---"
DEFAULT_DOCKER_CIDR="172.17.0.0/16"
CONFLICT=$(overlap_check "$DEFAULT_DOCKER_CIDR" "$ROUTE_TABLE" || true)
if [ -n "$CONFLICT" ]; then
  log "$FAIL Potential overlap with default Docker bridge $DEFAULT_DOCKER_CIDR:"
  echo "$CONFLICT"
  ((FINDINGS++))
else
  log "$PASS No route conflict with default Docker bridge $DEFAULT_DOCKER_CIDR"
fi

# Check daemon.json BIP setting
log ""
log "--- Check 2: daemon.json bip Setting ---"
if [ -f "$DAEMON_JSON" ]; then
  BIP=$(python3 -c "import json,sys; d=json.load(open('$DAEMON_JSON')); print(d.get('bip',''))" 2>/dev/null || \
        grep -o '"bip"[[:space:]]*:[[:space:]]*"[^"]*"' "$DAEMON_JSON" | grep -o '"[0-9./]*"' | tr -d '"' || true)
  if [ -n "$BIP" ]; then
    CONFLICT=$(overlap_check "$BIP" "$ROUTE_TABLE" || true)
    if [ -n "$CONFLICT" ]; then
      log "$FAIL bip $BIP conflicts with existing routes:"
      echo "$CONFLICT"
      ((FINDINGS++))
    else
      log "$PASS bip $BIP: no route conflicts"
    fi
  else
    log "$WARN bip not set in daemon.json — default 172.17.0.0/16 will be used"
  fi
else
  log "$WARN $DAEMON_JSON not found — using Docker defaults"
fi

# Check default-address-pools
log ""
log "--- Check 3: default-address-pools ---"
if [ -f "$DAEMON_JSON" ]; then
  POOLS=$(python3 -c "
import json
d=json.load(open('$DAEMON_JSON'))
pools=d.get('default-address-pools',[])
for p in pools: print(p.get('base',''))
" 2>/dev/null || true)
  if [ -n "$POOLS" ]; then
    POOL_CONFLICTS=0
    while IFS= read -r pool; do
      [ -z "$pool" ] && continue
      CONFLICT=$(overlap_check "$pool" "$ROUTE_TABLE" || true)
      if [ -n "$CONFLICT" ]; then
        log "$FAIL address-pool $pool conflicts with existing route:"
        echo "$CONFLICT"
        ((POOL_CONFLICTS++))
      else
        log "$PASS address-pool $pool: no conflicts"
      fi
    done <<< "$POOLS"
    [ "$POOL_CONFLICTS" -gt 0 ] && ((FINDINGS++))
  else
    log "$WARN default-address-pools not configured in daemon.json"
  fi
else
  log "$WARN daemon.json not found — skipping pool check"
fi

# Check existing Docker networks for conflicts
log ""
log "--- Check 4: Running Docker Networks ---"
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  DOCKER_NETS=$(docker network ls --format '{{.Name}}' | grep -v "^bridge$\|^host$\|^none$" || true)
  NET_CONFLICTS=0
  while IFS= read -r net; do
    [ -z "$net" ] && continue
    NET_CIDR=$(docker network inspect "$net" --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' 2>/dev/null || true)
    if [ -n "$NET_CIDR" ]; then
      CONFLICT=$(overlap_check "$NET_CIDR" "$ROUTE_TABLE" || true)
      if [ -n "$CONFLICT" ]; then
        log "$WARN Docker network '$net' ($NET_CIDR) may overlap with route:"
        echo "$CONFLICT"
        ((NET_CONFLICTS++))
      fi
    fi
  done <<< "$DOCKER_NETS"
  [ "$NET_CONFLICTS" -eq 0 ] && log "$PASS No Docker network CIDR conflicts detected"
else
  log "$WARN Docker not running — skipping live network check"
fi

log ""
log "=== Summary ==="
if [ "$FINDINGS" -eq 0 ]; then
  log "$PASS No IP conflicts detected"
  exit 0
else
  log "$FAIL $FINDINGS conflict(s) detected — update daemon.json with non-overlapping CIDRs"
  exit 1
fi
