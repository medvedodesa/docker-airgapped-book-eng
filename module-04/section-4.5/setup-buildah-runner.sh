#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./buildah-bundle}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
RUNNER_USER="${RUNNER_USER:-gitlab-runner}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"

# Install buildah from bundle or package
if [ -d "$BUNDLE_DIR" ]; then
  PKG=$(find "$BUNDLE_DIR" -name "buildah*.rpm" -o -name "buildah*.deb" 2>/dev/null | head -1 || true)
  if [ -n "$PKG" ]; then
    log "Installing buildah from bundle: $PKG"
    case "$PKG" in
      *.rpm) rpm -ivh "$PKG" 2>&1 | tail -3 ;;
      *.deb) dpkg -i "$PKG" 2>&1 | tail -3 ;;
    esac
  fi
elif command -v dnf &>/dev/null; then
  log "Installing buildah via dnf (requires local repo)..."
  dnf install -y buildah 2>&1 | tail -5
elif command -v apt-get &>/dev/null; then
  log "Installing buildah via apt..."
  apt-get install -y buildah 2>&1 | tail -5
fi

command -v buildah &>/dev/null || fail "buildah not installed"
log "buildah version: $(buildah --version)"

# Configure user namespaces
sysctl -w kernel.unprivileged_userns_clone=1 2>/dev/null || true
echo "kernel.unprivileged_userns_clone=1" > /etc/sysctl.d/99-buildah.conf

# Configure storage for runner user
RUNNER_HOME=$(getent passwd "$RUNNER_USER" | cut -d: -f6 || echo "/home/$RUNNER_USER")
RUNNER_UID=$(id -u "$RUNNER_USER")
RUNNER_GID=$(id -g "$RUNNER_USER")

mkdir -p "$RUNNER_HOME/.config/containers"
mkdir -p "$RUNNER_HOME/.local/share/containers"

# Storage config — use overlay driver
cat > "$RUNNER_HOME/.config/containers/storage.conf" << EOF
[storage]
  driver = "overlay"
  graphRoot = "$RUNNER_HOME/.local/share/containers/storage"
  runRoot = "/run/user/$RUNNER_UID/containers"

  [storage.options]
    ignore_chown_errors = "true"

  [storage.options.overlay]
    mount_program = "/usr/bin/fuse-overlayfs"
    mountopt = "nodev,metacopy=on"
EOF

# Registries config — only Harbor
cat > "$RUNNER_HOME/.config/containers/registries.conf" << EOF
[[registry]]
  location = "$HARBOR_HOST"
  insecure = false

[[registry.mirror]]
  location = "$HARBOR_HOST"

[aliases]
  "alpine" = "$HARBOR_HOST/base/alpine"
  "ubuntu" = "$HARBOR_HOST/base/ubuntu"
EOF

chown -R "$RUNNER_USER:$RUNNER_USER" "$RUNNER_HOME/.config" "$RUNNER_HOME/.local"

# Test build as runner user
log "Running test build..."
su -c "buildah from $HARBOR_HOST/base/alpine:latest && echo BUILD_OK" \
  -s /bin/bash "$RUNNER_USER" 2>/dev/null && \
  echo -e "${GREEN}[PASS]${NC} Buildah test build successful" || \
  echo -e "${YELLOW}[WARN]${NC} Test build failed — verify Harbor connectivity and credentials"

# Configure GitLab Runner to use buildah
RUNNER_CONFIG="/etc/gitlab-runner/config.toml"
if [ -f "$RUNNER_CONFIG" ]; then
  log ""
  log "GitLab Runner buildah usage example (add to job):"
  cat << 'EOF'
  # In .gitlab-ci.yml:
  build:
    image: registry.access.redhat.com/ubi9/buildah  # or harbor.internal equivalent
    variables:
      STORAGE_DRIVER: overlay
    before_script:
      - buildah login -u $CI_REGISTRY_USER -p $CI_REGISTRY_PASSWORD $CI_REGISTRY
    script:
      - buildah bud -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA .
      - buildah push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA
EOF
fi

echo ""
echo -e "${GREEN}[PASS]${NC} Buildah configured for user: $RUNNER_USER"
