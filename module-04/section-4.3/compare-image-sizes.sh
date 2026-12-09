#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

IMAGE1="${1:-}"
IMAGE2="${2:-}"
DOCKERFILE="${3:-Dockerfile}"

usage() {
  echo "Usage: $0 <image-before> <image-after> [Dockerfile]"
  echo "  Compares sizes layer-by-layer and reports reduction."
  exit 1
}
[ -z "$IMAGE1" ] || [ -z "$IMAGE2" ] && usage

echo "=== Docker Image Size Comparison ==="
echo "Before: $IMAGE1"
echo "After:  $IMAGE2"
echo ""

get_size_bytes() {
  docker inspect "$1" --format '{{.Size}}' 2>/dev/null || echo "0"
}

get_virtual_size() {
  docker inspect "$1" --format '{{.VirtualSize}}' 2>/dev/null || echo "0"
}

format_size() {
  local bytes="$1"
  if [ "$bytes" -gt 1073741824 ]; then
    echo "$(( bytes / 1073741824 ))GB"
  elif [ "$bytes" -gt 1048576 ]; then
    echo "$(( bytes / 1048576 ))MB"
  else
    echo "$(( bytes / 1024 ))KB"
  fi
}

# Pull images if not local
for img in "$IMAGE1" "$IMAGE2"; do
  if ! docker image inspect "$img" &>/dev/null 2>&1; then
    echo -e "${YELLOW}[INFO]${NC} Pulling: $img"
    docker pull "$img" 2>/dev/null || echo "Cannot pull $img"
  fi
done

SIZE1=$(get_size_bytes "$IMAGE1")
SIZE2=$(get_size_bytes "$IMAGE2")
VSIZE1=$(get_virtual_size "$IMAGE1")
VSIZE2=$(get_virtual_size "$IMAGE2")

echo "--- Image Sizes ---"
printf "%-40s %10s %12s\n" "IMAGE" "SIZE" "VIRTUAL"
printf "%-40s %10s %12s\n" "-----" "----" "-------"
printf "%-40s %10s %12s\n" "${IMAGE1:0:40}" "$(format_size "$SIZE1")" "$(format_size "$VSIZE1")"
printf "%-40s %10s %12s\n" "${IMAGE2:0:40}" "$(format_size "$SIZE2")" "$(format_size "$VSIZE2")"
echo ""

DIFF=$(( SIZE1 - SIZE2 ))
if [ "$SIZE1" -gt 0 ]; then
  REDUCTION=$(( DIFF * 100 / SIZE1 ))
else
  REDUCTION=0
fi

if [ "$DIFF" -gt 0 ]; then
  echo -e "${GREEN}Size reduction: $(format_size "$DIFF") (${REDUCTION}%)${NC}"
elif [ "$DIFF" -lt 0 ]; then
  echo -e "${RED}Size increase: $(format_size "$(( -DIFF ))") ($(( -REDUCTION ))%)${NC}"
else
  echo "No size change"
fi

# Layer-by-layer breakdown
echo ""
echo "--- Layer Breakdown: $IMAGE1 ---"
docker history "$IMAGE1" --format "{{.Size}}\t{{.CreatedBy}}" 2>/dev/null | \
  awk -F'\t' '{printf "%-10s %s\n", $1, substr($2,0,80)}' | head -20

echo ""
echo "--- Layer Breakdown: $IMAGE2 ---"
docker history "$IMAGE2" --format "{{.Size}}\t{{.CreatedBy}}" 2>/dev/null | \
  awk -F'\t' '{printf "%-10s %s\n", $1, substr($2,0,80)}' | head -20

# Multi-stage optimization tips
if [ -f "$DOCKERFILE" ]; then
  echo ""
  echo "--- Dockerfile Analysis ---"
  STAGE_COUNT=$(grep -c "^FROM" "$DOCKERFILE" 2>/dev/null || echo "1")
  echo "Stages: $STAGE_COUNT"
  if [ "$STAGE_COUNT" -eq 1 ]; then
    echo -e "${YELLOW}[TIP]${NC} Single-stage build detected."
    echo "      Multi-stage builds can reduce final image size by:"
    echo "      - Excluding build tools from production image"
    echo "      - Only copying compiled artifacts to final stage"
    echo "      - Using distroless or scratch as final base"
  else
    echo -e "${GREEN}[OK]${NC} Multi-stage build detected ($STAGE_COUNT stages)"
  fi
fi
