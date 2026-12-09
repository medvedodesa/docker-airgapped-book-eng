#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

DOCKERFILE="${1:-Dockerfile}"
HADOLINT_CONFIG="${HADOLINT_CONFIG:-.hadolint.yaml}"
FINDINGS=0

[ ! -f "$DOCKERFILE" ] && { echo -e "${RED}[ERROR]${NC} Dockerfile not found: $DOCKERFILE"; exit 1; }

# Create corporate .hadolint.yaml if not present
if [ ! -f "$HADOLINT_CONFIG" ]; then
  cat > "$HADOLINT_CONFIG" << 'EOF'
failure-threshold: error
format: tty
ignore:
  # Allow apt/yum without pinned versions in base image layer only
  # - DL3008  # apt-get: pin versions
  # - DL3013  # pip: pin versions
trustedRegistries:
  - harbor.internal
  - registry.access.redhat.com
  - registry.redhat.io
rules:
  # Require non-root user
  DL3002: true
  # Avoid latest tags
  DL3007: true
  # Use COPY not ADD
  DL3020: true
  # No sudo
  DL3004: true
  # No apt/yum upgrade or dist-upgrade
  DL3005: true
  DL3009: true
  # No wget to install packages
  DL3047: true
  # Shell: quote variables
  SC2086: true
  SC2046: true
EOF
  echo -e "${YELLOW}[INFO]${NC} Created $HADOLINT_CONFIG with corporate defaults"
fi

echo "=== Dockerfile Lint ==="
echo "File: $DOCKERFILE"
echo "Config: $HADOLINT_CONFIG"
echo ""

command -v hadolint &>/dev/null || {
  # Try running from Docker if local binary not available
  if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
    HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
    echo -e "${YELLOW}[INFO]${NC} hadolint not in PATH — trying Docker image"
    HADOLINT_OUTPUT=$(docker run --rm \
      -v "$(realpath "$DOCKERFILE"):/Dockerfile:ro" \
      -v "$(realpath "$HADOLINT_CONFIG"):/root/.config/hadolint.yaml:ro" \
      "$HARBOR_HOST/infra/hadolint:latest" hadolint /Dockerfile 2>/dev/null || \
      docker run --rm \
      -v "$(realpath "$DOCKERFILE"):/Dockerfile:ro" \
      hadolint/hadolint hadolint /Dockerfile 2>/dev/null || echo "ERROR: hadolint unavailable")

    if echo "$HADOLINT_OUTPUT" | grep -q "^ERROR:"; then
      echo -e "${RED}[ERROR]${NC} hadolint not available locally or via Docker"
      echo "Install: https://github.com/hadolint/hadolint/releases"
      exit 1
    fi

    echo "$HADOLINT_OUTPUT"
    ERRORS=$(echo "$HADOLINT_OUTPUT" | grep -c " error " 2>/dev/null || echo "0")
    WARNINGS=$(echo "$HADOLINT_OUTPUT" | grep -c " warning " 2>/dev/null || echo "0")
    echo ""
    echo "Errors: $ERRORS | Warnings: $WARNINGS"
    [ "$ERRORS" -gt 0 ] && exit 1 || exit 0
  fi
  echo -e "${RED}[ERROR]${NC} hadolint not available"
  exit 1
}

# Run hadolint with corporate config
HADOLINT_OUTPUT=$(hadolint --config "$HADOLINT_CONFIG" "$DOCKERFILE" 2>&1 || true)
EXIT_CODE=$?

if [ -n "$HADOLINT_OUTPUT" ]; then
  echo "$HADOLINT_OUTPUT"
  ERRORS=$(echo "$HADOLINT_OUTPUT" | grep -cE " error " 2>/dev/null || echo "0")
  WARNINGS=$(echo "$HADOLINT_OUTPUT" | grep -cE " warning " 2>/dev/null || echo "0")
  INFOS=$(echo "$HADOLINT_OUTPUT" | grep -cE " info " 2>/dev/null || echo "0")

  echo ""
  echo "Errors: $ERRORS | Warnings: $WARNINGS | Info: $INFOS"
  [ "$ERRORS" -gt 0 ] && {
    echo -e "${RED}[FAIL]${NC} Dockerfile has ERROR-level violations — fix before build"
    exit 1
  }
  [ "$WARNINGS" -gt 0 ] && echo -e "${YELLOW}[WARN]${NC} Warnings found — review before production"
else
  echo -e "${GREEN}[PASS]${NC} No violations found in $DOCKERFILE"
fi

exit "$EXIT_CODE"
