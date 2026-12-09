#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

INSTALLER="${1:-}"
HARBOR_HOSTNAME="${HARBOR_HOSTNAME:-harbor.internal}"
HARBOR_DATA_DIR="${HARBOR_DATA_DIR:-/data/harbor}"
HARBOR_CERT="${HARBOR_CERT:-/etc/harbor/certs/harbor.crt}"
HARBOR_KEY="${HARBOR_KEY:-/etc/harbor/certs/harbor.key}"
HARBOR_ADMIN_PASSWORD="${HARBOR_ADMIN_PASSWORD:-}"
INSTALL_DIR="${INSTALL_DIR:-/opt/harbor}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ -z "$INSTALLER" ] && fail "Usage: $0 <harbor-offline-installer.tgz>"
[ -z "$HARBOR_ADMIN_PASSWORD" ] && fail "Set HARBOR_ADMIN_PASSWORD env var"
[ ! -f "$INSTALLER" ] && fail "Installer not found: $INSTALLER"

log "=== Harbor Installation ==="
log "Installer: $INSTALLER"
log "Hostname:  $HARBOR_HOSTNAME"

# Prerequisite checks
log "Checking prerequisites..."
command -v docker &>/dev/null || fail "Docker not installed"
docker info &>/dev/null 2>&1 || fail "Docker daemon not running"
docker compose version &>/dev/null 2>&1 || \
  docker-compose --version &>/dev/null 2>&1 || fail "docker-compose not found"
[ -f "$HARBOR_CERT" ] || fail "TLS cert not found: $HARBOR_CERT (run generate-harbor-certs.sh first)"
[ -f "$HARBOR_KEY" ]  || fail "TLS key not found: $HARBOR_KEY"

# Verify installer integrity if SHA256SUMS available
INSTALLER_DIR=$(dirname "$INSTALLER")
SUMS_FILE="$INSTALLER_DIR/$(basename "$INSTALLER").sha256sum"
if [ -f "$SUMS_FILE" ]; then
  log "Verifying installer checksum..."
  EXPECTED=$(cat "$SUMS_FILE" | awk '{print $1}')
  ACTUAL=$(sha256sum "$INSTALLER" | awk '{print $1}')
  [ "$ACTUAL" = "$EXPECTED" ] || fail "Installer checksum mismatch — do not install"
  log "Checksum: OK"
fi

# Extract
log "Extracting installer..."
mkdir -p "$(dirname "$INSTALL_DIR")"
tar -xzf "$INSTALLER" -C "$(dirname "$INSTALL_DIR")"
EXTRACTED=$(find "$(dirname "$INSTALL_DIR")" -maxdepth 1 -name "harbor" -type d | head -1)
[ -z "$EXTRACTED" ] && fail "Harbor directory not found after extraction"
INSTALL_DIR="$EXTRACTED"

log "Harbor extracted to: $INSTALL_DIR"

# Configure harbor.yml
HARBOR_YML="$INSTALL_DIR/harbor.yml"
[ ! -f "$HARBOR_YML" ] && cp "$INSTALL_DIR/harbor.yml.tmpl" "$HARBOR_YML"

log "Configuring harbor.yml..."
sed -i "s|hostname: reg.mydomain.com|hostname: $HARBOR_HOSTNAME|" "$HARBOR_YML"
sed -i "s|# https:|https:|" "$HARBOR_YML"
sed -i "s|#   certificate: /your/certificate/path|  certificate: $HARBOR_CERT|" "$HARBOR_YML"
sed -i "s|#   private_key: /your/private/key/path|  private_key: $HARBOR_KEY|" "$HARBOR_YML"
sed -i "s|harbor_admin_password: Harbor12345|harbor_admin_password: $HARBOR_ADMIN_PASSWORD|" "$HARBOR_YML"
sed -i "s|data_volume: /data|data_volume: $HARBOR_DATA_DIR|" "$HARBOR_YML"

mkdir -p "$HARBOR_DATA_DIR"

# Run prepare
log "Running prepare script..."
"$INSTALL_DIR/prepare" 2>&1 | tee /tmp/harbor-prepare.log | tail -20

# Run install
log "Running install script (this may take 2-5 minutes)..."
"$INSTALL_DIR/install.sh" --with-trivy 2>&1 | tee /tmp/harbor-install.log | tail -30

# Wait for Harbor to be healthy
log "Waiting for Harbor to be fully operational..."
RETRIES=30
while [ "$RETRIES" -gt 0 ]; do
  HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" "https://$HARBOR_HOSTNAME/health" 2>/dev/null || echo "000")
  if [ "$HTTP_CODE" = "200" ]; then
    break
  fi
  log "  Waiting... ($RETRIES retries left, current HTTP $HTTP_CODE)"
  sleep 10; ((RETRIES--))
done

[ "$RETRIES" -eq 0 ] && fail "Harbor did not become healthy within timeout"

echo -e "${GREEN}[PASS]${NC} Harbor installation complete"
echo "  URL:   https://$HARBOR_HOSTNAME"
echo "  Admin: admin / [HARBOR_ADMIN_PASSWORD]"
echo ""
echo "Run verify-harbor-install.sh to complete verification"
