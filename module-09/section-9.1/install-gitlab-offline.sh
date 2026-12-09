#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./gitlab-bundle}"
GITLAB_HOSTNAME="${GITLAB_HOSTNAME:-gitlab.internal}"
GITLAB_DATA="${GITLAB_DATA:-/var/opt/gitlab}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

# Find package
PKG=$(find "$BUNDLE_DIR" -name "gitlab-ce*.rpm" -o -name "gitlab-ce*.deb" 2>/dev/null | sort -V | tail -1 || true)
[ -z "$PKG" ] && fail "GitLab CE package not found in $BUNDLE_DIR"

log "=== GitLab CE Offline Installation ==="
log "Package: $PKG"
log "Hostname: $GITLAB_HOSTNAME"

# Verify checksum
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  log "Verifying bundle integrity..."
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet 2>/dev/null | grep "$(basename "$PKG")" || \
    log "Checksum not found for package — proceeding"
  popd > /dev/null
fi

# Install package
case "$PKG" in
  *.rpm) rpm -ivh "$PKG" 2>&1 | tail -5 ;;
  *.deb) DEBIAN_FRONTEND=noninteractive dpkg -i "$PKG" 2>&1 | tail -5 ;;
esac

log "GitLab package installed: $(gitlab-ctl --version 2>/dev/null | head -1 || echo 'version unknown')"

# Create base configuration
GITLAB_CONF="/etc/gitlab/gitlab.rb"
cat > "$GITLAB_CONF" << EOF
# GitLab CE — air-gapped enclave configuration
# Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)

external_url 'https://$GITLAB_HOSTNAME'
gitlab_rails['time_zone'] = 'UTC'

# TLS
nginx['ssl_certificate'] = '/etc/gitlab/ssl/$GITLAB_HOSTNAME.crt'
nginx['ssl_certificate_key'] = '/etc/gitlab/ssl/$GITLAB_HOSTNAME.key'
nginx['redirect_http_to_https'] = true

# Data directories
git_data_dirs({'default' => {'path' => '$GITLAB_DATA/repositories'}})
gitlab_rails['uploads_directory'] = '$GITLAB_DATA/uploads'
gitlab_rails['shared_path'] = '$GITLAB_DATA/shared'
backup_path = '$GITLAB_DATA/backups'

# Disable external connections
gitlab_rails['usage_ping_enabled'] = false
gitlab_rails['sentry_enabled'] = false
gitlab_rails['gravatar_enabled'] = false

# SMTP (internal relay)
gitlab_rails['smtp_enable'] = false
EOF

mkdir -p /etc/gitlab/ssl "$GITLAB_DATA"

log "Config: $GITLAB_CONF"
log ""
echo -e "${YELLOW}[NEXT]${NC} 1. Copy TLS certs to /etc/gitlab/ssl/"
echo -e "${YELLOW}[NEXT]${NC} 2. Run configure-gitlab-airgap.sh"
echo -e "${YELLOW}[NEXT]${NC} 3. Run: gitlab-ctl reconfigure"
