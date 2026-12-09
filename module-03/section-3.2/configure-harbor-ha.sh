#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

PRIMARY_HOST="${PRIMARY_HOST:-harbor-primary.internal}"
STANDBY_HOST="${STANDBY_HOST:-harbor-standby.internal}"
SHARED_STORAGE="${SHARED_STORAGE:-/mnt/harbor-shared}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
SSH_USER="${SSH_USER:-root}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ -z "$HARBOR_PASSWORD" ] && fail "Set HARBOR_PASSWORD"

log "=== Harbor Active-Standby HA Configuration ==="
log "Primary: $PRIMARY_HOST"
log "Standby: $STANDBY_HOST"
log "Shared storage: $SHARED_STORAGE"

# Verify both hosts are reachable
for host in "$PRIMARY_HOST" "$STANDBY_HOST"; do
  if ssh -o ConnectTimeout=5 -o BatchMode=yes "$SSH_USER@$host" "echo ok" &>/dev/null 2>&1; then
    log "SSH $host: OK"
  else
    fail "Cannot SSH to $host"
  fi
done

# Configure shared NFS mount on both hosts
log ""
log "--- Shared Storage Configuration ---"
NFS_SERVER="${NFS_SERVER:-}"
if [ -n "$NFS_SERVER" ]; then
  for host in "$PRIMARY_HOST" "$STANDBY_HOST"; do
    log "Mounting shared storage on $host..."
    ssh "$SSH_USER@$host" "
      mkdir -p $SHARED_STORAGE
      mount -t nfs $NFS_SERVER:$SHARED_STORAGE $SHARED_STORAGE || true
      echo '$NFS_SERVER:$SHARED_STORAGE $SHARED_STORAGE nfs defaults,_netdev 0 0' >> /etc/fstab
    " 2>&1
  done
else
  warn "NFS_SERVER not set — assuming $SHARED_STORAGE is already mounted on both hosts"
fi

# Configure replication from primary to standby
log ""
log "--- Harbor Replication Policy (Primary → Standby) ---"
API="https://$PRIMARY_HOST/api/v2.0"
AUTH="-u admin:$HARBOR_PASSWORD"
CURL="curl -sk $AUTH -H 'Content-Type: application/json'"

# Create registry endpoint for standby
ENDPOINT_JSON=$(cat << EOF
{
  "name": "harbor-standby",
  "type": "harbor",
  "url": "https://$STANDBY_HOST",
  "credential": {
    "access_key": "admin",
    "access_secret": "$HARBOR_PASSWORD",
    "type": "basic"
  },
  "insecure": false
}
EOF
)

log "Creating replication endpoint for standby..."
curl -sk $AUTH -H "Content-Type: application/json" \
  -X POST "$API/registries" \
  -d "$ENDPOINT_JSON" 2>&1 || warn "Endpoint may already exist"

ENDPOINT_ID=$(curl -sk $AUTH "$API/registries?name=harbor-standby" | \
  python3 -c "import json,sys; r=json.load(sys.stdin); print(r[0]['id'] if r else 0)" 2>/dev/null || echo "0")

if [ "$ENDPOINT_ID" != "0" ]; then
  # Create replication policy for all projects
  POLICY_JSON=$(cat << EOF
{
  "name": "full-replication-to-standby",
  "src_registry": null,
  "dest_registry": {"id": $ENDPOINT_ID},
  "dest_namespace": "",
  "filters": [],
  "trigger": {
    "type": "event_based",
    "trigger_settings": {}
  },
  "deletion": false,
  "override": true,
  "enabled": true,
  "description": "Active-standby HA replication from primary to standby"
}
EOF
  )

  curl -sk $AUTH -H "Content-Type: application/json" \
    -X POST "$API/replication/policies" \
    -d "$POLICY_JSON" 2>&1 | python3 -m json.tool 2>/dev/null || true

  log "Replication policy created: primary → standby"
fi

log ""
log "--- HA Configuration Summary ---"
log "Primary: https://$PRIMARY_HOST (read/write)"
log "Standby: https://$STANDBY_HOST (replicated, failover)"
echo ""
warn "Failover procedure (manual):"
warn "  1. Verify standby is current: check-replication-status.sh"
warn "  2. Update DNS harbor.internal → $STANDBY_HOST"
warn "  3. Notify operators, update runbook"
warn "  4. When primary recovers, reverse replication direction"
