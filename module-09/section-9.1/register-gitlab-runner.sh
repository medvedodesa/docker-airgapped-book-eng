#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

GITLAB_URL="${GITLAB_URL:-https://gitlab.internal}"
REGISTRATION_TOKEN="${REGISTRATION_TOKEN:-}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
RUNNER_NAME="${RUNNER_NAME:-$(hostname)-docker}"
RUNNER_TAG="${RUNNER_TAG:-airgap,docker}"
CONCURRENT="${CONCURRENT:-4}"

[ -z "$REGISTRATION_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set REGISTRATION_TOKEN"; exit 1; }
command -v gitlab-runner &>/dev/null || { echo -e "${RED}[ERROR]${NC} gitlab-runner not installed"; exit 1; }

echo "=== GitLab Runner Registration ==="
echo "GitLab: $GITLAB_URL"
echo "Runner: $RUNNER_NAME | Tags: $RUNNER_TAG"

# Register runner
gitlab-runner register \
  --non-interactive \
  --url "$GITLAB_URL" \
  --registration-token "$REGISTRATION_TOKEN" \
  --executor "docker" \
  --docker-image "$HARBOR_HOST/infra/alpine:latest" \
  --name "$RUNNER_NAME" \
  --tag-list "$RUNNER_TAG" \
  --docker-pull-policy "if-not-present" \
  --docker-allowed-images "$HARBOR_HOST/*" \
  --docker-privileged=false \
  --docker-disable-cache=false \
  --docker-volumes "/cache" \
  --run-untagged=false \
  --locked=false \
  --tls-ca-file "/etc/ssl/certs/gitlab-ca.crt" 2>/dev/null

# Configure concurrent jobs and other settings
RUNNER_CONFIG="/etc/gitlab-runner/config.toml"
if [ -f "$RUNNER_CONFIG" ]; then
  # Set concurrent limit
  sed -i "s/^concurrent = .*/concurrent = $CONCURRENT/" "$RUNNER_CONFIG"

  # Ensure Harbor is the only allowed registry
  if ! grep -q "allowed_pull_policies" "$RUNNER_CONFIG"; then
    cat >> "$RUNNER_CONFIG" << EOF

# Air-gap: only pull from Harbor, never from internet registries
EOF
  fi

  echo -e "${GREEN}[PASS]${NC} Runner config: $RUNNER_CONFIG"
fi

# Restart runner service
systemctl restart gitlab-runner 2>/dev/null || gitlab-runner restart 2>/dev/null || true
sleep 3

if systemctl is-active --quiet gitlab-runner 2>/dev/null; then
  echo -e "${GREEN}[PASS]${NC} GitLab Runner running"
  gitlab-runner list 2>/dev/null | head -10
else
  echo -e "${YELLOW}[WARN]${NC} Runner service status unclear — check: gitlab-runner status"
fi

echo ""
echo "Verify: gitlab-runner verify --name $RUNNER_NAME"
