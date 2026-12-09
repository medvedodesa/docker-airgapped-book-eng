#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
BENCH_IMAGE="${BENCH_IMAGE:-$HARBOR_HOST/infra/docker-bench-security:latest}"
REPORT_DIR="${REPORT_DIR:-/var/log/docker-bench}"
REPORT_FILE="$REPORT_DIR/bench-$(hostname)-$(date +%Y%m%d%H%M%S).log"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

mkdir -p "$REPORT_DIR"

log "=== Docker Bench for Security (CIS Benchmark) ==="
log "Image: $BENCH_IMAGE"
log "Report: $REPORT_FILE"

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || fail "Docker not available"

# Verify image is available from Harbor (not Docker Hub)
if ! docker image inspect "$BENCH_IMAGE" &>/dev/null 2>&1; then
  log "Pulling benchmark image from Harbor..."
  docker pull "$BENCH_IMAGE" 2>/dev/null || {
    fail "Cannot pull $BENCH_IMAGE from Harbor."
  }
fi

log "Running CIS Docker Benchmark..."
docker run --rm \
  --net host \
  --pid host \
  --userns host \
  --cap-add audit_control \
  -e DOCKER_CONTENT_TRUST="$DOCKER_CONTENT_TRUST" \
  -v /etc:/etc:ro \
  -v /lib/systemd/system:/lib/systemd/system:ro \
  -v /usr/bin/containerd:/usr/bin/containerd:ro \
  -v /usr/bin/runc:/usr/bin/runc:ro \
  -v /usr/lib/systemd:/usr/lib/systemd:ro \
  -v /var/lib:/var/lib:ro \
  -v /var/run/docker.sock:/var/run/docker.sock:ro \
  --label docker_bench_security \
  "$BENCH_IMAGE" 2>&1 | tee "$REPORT_FILE"

# Parse results
PASS_COUNT=$(grep -c "\[PASS\]" "$REPORT_FILE" 2>/dev/null || echo "0")
WARN_COUNT=$(grep -c "\[WARN\]" "$REPORT_FILE" 2>/dev/null || echo "0")
INFO_COUNT=$(grep -c "\[INFO\]" "$REPORT_FILE" 2>/dev/null || echo "0")
NOTE_COUNT=$(grep -c "\[NOTE\]" "$REPORT_FILE" 2>/dev/null || echo "0")

echo ""
echo "=== CIS Benchmark Summary ==="
echo -e "${GREEN}PASS:${NC} $PASS_COUNT"
echo -e "${YELLOW}WARN:${NC} $WARN_COUNT"
echo "INFO: $INFO_COUNT | NOTE: $NOTE_COUNT"
echo ""
echo "Report: $REPORT_FILE"
echo ""

if [ "$WARN_COUNT" -gt 0 ]; then
  echo -e "${YELLOW}[WARN]${NC} $WARN_COUNT CIS benchmark warnings"
  echo "       Review WARN items for Level 1 compliance"
  echo "       Key items: Docker daemon config, container runtime, network settings"
fi

if [ "$PASS_COUNT" -gt 0 ]; then
  echo -e "${GREEN}[PASS]${NC} $PASS_COUNT checks passed"
fi
