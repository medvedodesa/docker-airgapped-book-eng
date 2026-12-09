#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FINDINGS=0

log() { echo -e "$1"; }

# Known compatibility matrix: docker-ce → minimum containerd.io version
# Format: "docker_major.minor:min_containerd_major.minor"
declare -A COMPAT_MATRIX=(
  ["26.1"]="1.6"
  ["26.0"]="1.6"
  ["25.0"]="1.6"
  ["24.0"]="1.6"
  ["23.0"]="1.6"
  ["20.10"]="1.4"
)

version_ge() {
  # Returns 0 if $1 >= $2 (semver comparison)
  [ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" = "$2" ]
}

log "=== Docker Version Compatibility Check ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Get installed versions
log "--- Installed Versions ---"
DOCKER_VER=""
CONTAINERD_VER=""
RUNC_VER=""

if command -v docker &>/dev/null; then
  DOCKER_VER=$(docker version --format '{{.Server.Version}}' 2>/dev/null || \
               docker --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || echo "")
  log "docker-ce:      ${DOCKER_VER:-not installed}"
fi

if command -v containerd &>/dev/null; then
  CONTAINERD_VER=$(containerd --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || echo "")
  log "containerd.io:  ${CONTAINERD_VER:-not installed}"
fi

if command -v runc &>/dev/null; then
  RUNC_VER=$(runc --version 2>/dev/null | grep "runc version" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || echo "")
  log "runc:           ${RUNC_VER:-not installed}"
fi

log ""

# Check compatibility
log "--- Compatibility Matrix Check ---"
if [ -n "$DOCKER_VER" ] && [ -n "$CONTAINERD_VER" ]; then
  DOCKER_SHORT="${DOCKER_VER%.*}"  # e.g., "26.1" from "26.1.4"
  MIN_CONTAINERD="${COMPAT_MATRIX[$DOCKER_SHORT]:-}"

  if [ -n "$MIN_CONTAINERD" ]; then
    if version_ge "$CONTAINERD_VER" "$MIN_CONTAINERD"; then
      log "$PASS docker-ce $DOCKER_VER + containerd.io $CONTAINERD_VER: compatible"
    else
      log "$FAIL containerd.io $CONTAINERD_VER is below minimum $MIN_CONTAINERD for docker-ce $DOCKER_VER"
      ((FINDINGS++))
    fi
  else
    log "$WARN docker-ce $DOCKER_VER: not in compatibility matrix — verify manually"
  fi
elif [ -z "$DOCKER_VER" ]; then
  log "$WARN docker-ce not installed — checking bundle compatibility only"
fi

# OS compatibility check (source vs target should match)
log ""
log "--- OS Version Check ---"
if [ -f /etc/os-release ]; then
  . /etc/os-release
  log "Current OS: $PRETTY_NAME ($ID $VERSION_ID)"
  log "$WARN Verify: bundle was downloaded on $ID $VERSION_ID and will be installed on same OS/version"
  log "      Mixing RHEL 8 packages on RHEL 9 (or vice versa) causes missing dependencies"
fi

# Bundle directory check
log ""
log "--- Bundle Contents Check ---"
BUNDLE_DIR="${BUNDLE_DIR:-./docker-bundle}"
if [ -d "$BUNDLE_DIR" ]; then
  MANIFEST="$BUNDLE_DIR/versions-manifest.txt"
  if [ -f "$MANIFEST" ]; then
    SOURCE_OS=$(grep "Source host:" "$MANIFEST" | cut -d'(' -f2 | tr -d ')' || echo "unknown")
    BUNDLE_DOCKER=$(grep "Docker CE version:" "$MANIFEST" | awk '{print $NF}' || echo "unknown")
    log "Bundle Docker version: $BUNDLE_DOCKER"
    log "Bundle source OS: $SOURCE_OS"

    CURRENT_OS=$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME" || echo "unknown")
    if [ "$SOURCE_OS" = "$CURRENT_OS" ]; then
      log "$PASS Bundle OS matches current host OS"
    else
      log "$WARN Bundle source OS ($SOURCE_OS) differs from current ($CURRENT_OS)"
      log "      Dependency resolution may fail — use matching OS for bundle preparation"
      ((FINDINGS++))
    fi
  else
    log "$WARN versions-manifest.txt not found in $BUNDLE_DIR"
  fi
else
  log "$WARN Bundle directory $BUNDLE_DIR not found — set BUNDLE_DIR env var to check bundle"
fi

log ""
log "=== Summary ==="
if [ "$FINDINGS" -eq 0 ]; then
  log "$PASS Version compatibility verified"
  exit 0
else
  log "$FAIL $FINDINGS compatibility issue(s) found"
  exit 1
fi
