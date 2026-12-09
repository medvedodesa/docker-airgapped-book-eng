#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./buildkit-bundle}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
RUNNER_USER="${RUNNER_USER:-gitlab-runner}"
BUILDKIT_VERSION="${BUILDKIT_VERSION:-v0.13.0}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

BUILDKITD_BIN=$(find "$BUNDLE_DIR" -name "buildkitd" -type f 2>/dev/null | head -1 || true)
BUILDCTL_BIN=$(find "$BUNDLE_DIR" -name "buildctl" -type f 2>/dev/null | head -1 || true)

[ -z "$BUILDKITD_BIN" ] && fail "buildkitd binary not found in $BUNDLE_DIR"

log "=== Rootless BuildKit Setup ==="
log "Runner user: $RUNNER_USER"

# Install binaries
install -m 0755 "$BUILDKITD_BIN" /usr/local/bin/buildkitd
[ -n "$BUILDCTL_BIN" ] && install -m 0755 "$BUILDCTL_BIN" /usr/local/bin/buildctl

# Enable user namespaces
UNSHARE_MIN=$(sysctl -n kernel.unprivileged_userns_clone 2>/dev/null || echo "1")
if [ "$UNSHARE_MIN" = "0" ]; then
  sysctl -w kernel.unprivileged_userns_clone=1
  echo "kernel.unprivileged_userns_clone=1" > /etc/sysctl.d/99-userns.conf
  log "User namespaces enabled"
fi

# Configure storage for runner user
RUNNER_HOME=$(getent passwd "$RUNNER_USER" | cut -d: -f6 || echo "/home/$RUNNER_USER")
mkdir -p "$RUNNER_HOME/.config/buildkit"

cat > "$RUNNER_HOME/.config/buildkit/buildkitd.toml" << EOF
[worker.oci]
  enabled = true
  platforms = ["linux/amd64"]
  snapshotter = "overlayfs"

# Only allow Harbor as registry
[registry."$HARBOR_HOST"]
  mirrors = []
  http = false
  insecure = false
  ca = ["/etc/ssl/certs/harbor-ca.crt"]

# Cache mounts for faster builds
[worker.containerd]
  namespace = "buildkit"

[grpc]
  address = ["unix:///run/user/$(id -u $RUNNER_USER)/buildkit/buildkitd.sock"]
EOF
chown -R "$RUNNER_USER:$RUNNER_USER" "$RUNNER_HOME/.config"

# Systemd user service for buildkitd
mkdir -p "$RUNNER_HOME/.config/systemd/user"
cat > "$RUNNER_HOME/.config/systemd/user/buildkitd.service" << EOF
[Unit]
Description=BuildKit Daemon (rootless)
After=default.target

[Service]
ExecStart=/usr/local/bin/buildkitd --config=%h/.config/buildkit/buildkitd.toml
Restart=always

[Install]
WantedBy=default.target
EOF
chown "$RUNNER_USER:$RUNNER_USER" "$RUNNER_HOME/.config/systemd/user/buildkitd.service"

# Enable for runner user
su -c "systemctl --user daemon-reload && systemctl --user enable --now buildkitd" \
  -s /bin/bash "$RUNNER_USER" 2>/dev/null || log "Enable manually: systemctl --user enable --now buildkitd"

sleep 3
if su -c "buildctl debug workers 2>/dev/null | grep -q 'linux'" -s /bin/bash "$RUNNER_USER" 2>/dev/null; then
  echo -e "${GREEN}[PASS]${NC} Rootless BuildKit running"
else
  echo -e "${YELLOW}[WARN]${NC} BuildKit may still be starting — check: su - $RUNNER_USER -c 'buildctl debug workers'"
fi

log "Build command: buildctl build --frontend=dockerfile.v0 --local context=. --local dockerfile=. --output type=image,name=$HARBOR_HOST/app/myimage:latest,push=true"
