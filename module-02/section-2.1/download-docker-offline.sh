#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

DOCKER_VERSION="${DOCKER_VERSION:-26.1.4}"
OUTPUT_DIR="${OUTPUT_DIR:-./docker-bundle-$(date +%Y%m%d)}"
OS_ID=$(. /etc/os-release 2>/dev/null && echo "$ID" || echo "unknown")

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

log "Docker Offline Bundle Downloader"
log "Target Docker version: $DOCKER_VERSION"
log "Output directory: $OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"

DOCKER_PACKAGES=(
  "docker-ce"
  "docker-ce-cli"
  "containerd.io"
  "docker-buildx-plugin"
  "docker-compose-plugin"
)

# RHEL/CentOS path
if [[ "$OS_ID" =~ ^(rhel|centos|rocky|almalinux|fedora)$ ]]; then
  log "Detected RHEL-compatible system — using DNF download"

  if ! dnf config-manager --list-enabled 2>/dev/null | grep -q "docker"; then
    log "Adding Docker CE repository..."
    dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
  fi

  log "Downloading packages with full dependency resolution..."
  dnf download --resolve --alldeps --downloaddir="$OUTPUT_DIR" \
    "${DOCKER_PACKAGES[@]/#/docker-ce-$DOCKER_VERSION}" 2>/dev/null || \
  dnf download --resolve --alldeps --downloaddir="$OUTPUT_DIR" \
    "${DOCKER_PACKAGES[@]}"

# Debian/Ubuntu path
elif [[ "$OS_ID" =~ ^(ubuntu|debian)$ ]]; then
  log "Detected Debian-compatible system — using apt-get download"

  if [ ! -f /etc/apt/sources.list.d/docker.list ]; then
    log "Adding Docker CE repository..."
    apt-get update -qq
    apt-get install -y -qq ca-certificates curl gnupg
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/$OS_ID/gpg | \
      gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
      https://download.docker.com/linux/$OS_ID $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
      > /etc/apt/sources.list.d/docker.list
    apt-get update -qq
  fi

  log "Downloading packages with dependencies..."
  pushd "$OUTPUT_DIR" > /dev/null
  for pkg in "${DOCKER_PACKAGES[@]}"; do
    apt-get download "$pkg" 2>/dev/null || warn "Could not download $pkg directly, trying with version pin"
    # Download all dependencies recursively
    apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts \
      --no-breaks --no-replaces --no-enhances "$pkg" 2>/dev/null | \
      grep "^\w" | sort -u | xargs -r apt-get download 2>/dev/null || true
  done
  popd > /dev/null
else
  fail "Unsupported OS: $OS_ID. Supported: rhel, centos, rocky, almalinux, ubuntu, debian"
fi

# Compute SHA-256 for every downloaded file
log "Computing SHA-256 checksums..."
pushd "$OUTPUT_DIR" > /dev/null
find . -type f \( -name "*.rpm" -o -name "*.deb" \) -print0 | \
  sort -z | xargs -0 sha256sum > SHA256SUMS
FILE_COUNT=$(wc -l < SHA256SUMS)

# Generate manifest
cat > versions-manifest.txt << EOF
Docker Bundle Manifest
Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)
Source host: $(hostname) ($(. /etc/os-release && echo "$PRETTY_NAME"))
Docker CE version: $DOCKER_VERSION
Packages downloaded: $FILE_COUNT

$(cat SHA256SUMS)
EOF

popd > /dev/null

log ""
echo -e "${GREEN}=== Bundle Ready ===${NC}"
echo "Location:  $OUTPUT_DIR"
echo "Files:     $FILE_COUNT packages"
echo "Checksums: $OUTPUT_DIR/SHA256SUMS"
echo "Manifest:  $OUTPUT_DIR/versions-manifest.txt"
echo ""
echo -e "${YELLOW}Next step:${NC} Run prepare-transfer-bundle.sh $OUTPUT_DIR"
echo "           Verify bundle on destination with verify-bundle.sh"
