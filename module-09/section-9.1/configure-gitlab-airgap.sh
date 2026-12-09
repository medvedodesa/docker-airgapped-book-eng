#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

GITLAB_HOSTNAME="${GITLAB_HOSTNAME:-gitlab.internal}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
GITLAB_CONF="/etc/gitlab/gitlab.rb"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -f "$GITLAB_CONF" ] && fail "GitLab not installed: $GITLAB_CONF not found"

log "=== GitLab Air-Gap Configuration ==="

# Apply air-gap settings to gitlab.rb
apply_setting() {
  local key="$1" value="$2"
  if grep -q "^${key}" "$GITLAB_CONF"; then
    sed -i "s|^${key}.*|${key} = ${value}|" "$GITLAB_CONF"
  else
    echo "${key} = ${value}" >> "$GITLAB_CONF"
  fi
}

# Disable all outbound connections
log "Disabling outbound connections..."
apply_setting "gitlab_rails['usage_ping_enabled']" "false"
apply_setting "gitlab_rails['sentry_enabled']" "false"
apply_setting "gitlab_rails['gravatar_enabled']" "false"
apply_setting "gitlab_rails['signup_enabled']" "false"
apply_setting "gitlab_rails['gitlab_shell_ssh_port']" "22"

# Disable Kubernetes integration
apply_setting "gitlab_rails['kubernetes_enabled']" "false"

# Configure internal package registry mirror (Nexus)
if [ -n "${NEXUS_HOST:-}" ]; then
  apply_setting "gitlab_rails['packages_enabled']" "false"
fi

# Configure container registry to use Harbor
apply_setting "registry_external_url" "'https://$HARBOR_HOST'"
apply_setting "gitlab_rails['registry_enabled']" "false"
log "Container registry: delegated to Harbor"

# Set Git config defaults
cat >> "$GITLAB_CONF" << 'EOF'

# Git rate limiting
gitlab_rails['rate_limiting_response_text'] = 'Rate limit exceeded'

# Disable automatic updates check
gitlab_rails['check_namespace_plan'] = false
gitlab_rails['allow_local_requests_from_hooks_and_services'] = false
EOF

# Apply configuration
log "Running gitlab-ctl reconfigure..."
gitlab-ctl reconfigure 2>&1 | tail -20

# Wait for services
RETRIES=20
while ! gitlab-ctl status 2>/dev/null | grep -q "run:" && [ "$RETRIES" -gt 0 ]; do
  sleep 5; ((RETRIES--))
done

if gitlab-ctl status 2>/dev/null | grep -q "run: puma"; then
  echo -e "${GREEN}[PASS]${NC} GitLab services running"
else
  echo -e "${YELLOW}[WARN]${NC} Some services may still be starting — check: gitlab-ctl status"
fi

log "Run gitlab-rake gitlab:check to verify installation"
