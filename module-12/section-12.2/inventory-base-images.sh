#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
SCAN_DIR="${SCAN_DIR:-.}"
REPORT="base-image-inventory-$(date +%Y%m%d).csv"
STALE_DAYS="${STALE_DAYS:-30}"

echo "=== Base Image Inventory ==="
echo "Scanning Dockerfiles in: $SCAN_DIR"
echo "Harbor: $HARBOR_HOST"
echo ""

# Extract FROM statements from all Dockerfiles
echo "dockerfile,base_image,in_harbor,harbor_updated,stale,scan_status" > "$REPORT"

mapfile -t DOCKERFILES < <(find "$SCAN_DIR" -name "Dockerfile" -o -name "Dockerfile.*" 2>/dev/null | head -50)

if [ "${#DOCKERFILES[@]}" -eq 0 ]; then
  echo -e "$WARN No Dockerfiles found in $SCAN_DIR"
  exit 0
fi

declare -A BASE_IMAGES=()

for df in "${DOCKERFILES[@]}"; do
  while IFS= read -r line; do
    IMAGE=$(echo "$line" | awk '{print $2}' | grep -v "^scratch$\|^--platform")
    [ -z "$IMAGE" ] && continue
    BASE_IMAGES["$IMAGE"]="$df"
  done < <(grep -i "^FROM" "$df" 2>/dev/null || true)
done

printf "%-45s %-12s %-20s %-s\n" "BASE_IMAGE" "IN_HARBOR" "LAST_UPDATED" "SOURCE_FILE"
printf "%-45s %-12s %-20s %-s\n" "----------" "---------" "------------" "-----------"

NOW=$(date +%s)

for image in "${!BASE_IMAGES[@]}"; do
  DF="${BASE_IMAGES[$image]}"
  IN_HARBOR="no"
  HARBOR_DATE=""
  STALE="N/A"
  SCAN_STATUS="unknown"

  # Check if image exists in Harbor
  # Normalize image name for Harbor API
  IMG_NO_TAG="${image%:*}"
  TAG="${image##*:}"
  [ "$TAG" = "$IMG_NO_TAG" ] && TAG="latest"

  # Strip registry prefix if present
  IMG_PATH=$(echo "$IMG_NO_TAG" | sed 's|^[^/]*/||' | sed 's|^[^/]*/||')

  if [ -n "$HARBOR_PASSWORD" ]; then
    HARBOR_INFO=$(curl -sk -u "$HARBOR_USER:$HARBOR_PASSWORD" \
      "https://$HARBOR_HOST/api/v2.0/projects/base/repositories?name=$IMG_PATH" 2>/dev/null || echo "[]")

    if echo "$HARBOR_INFO" | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if d else 1)" 2>/dev/null; then
      IN_HARBOR="yes"
      HARBOR_DATE=$(echo "$HARBOR_INFO" | python3 -c "
import json,sys
repos=json.load(sys.stdin)
if repos: print(repos[0].get('update_time','')[:10])
" 2>/dev/null || echo "")

      if [ -n "$HARBOR_DATE" ]; then
        HARBOR_EPOCH=$(date -d "$HARBOR_DATE" +%s 2>/dev/null || echo "0")
        DAYS_OLD=$(( (NOW - HARBOR_EPOCH) / 86400 ))
        STALE=$([ "$DAYS_OLD" -gt "$STALE_DAYS" ] && echo "YES(${DAYS_OLD}d)" || echo "no($DAYS_OLD d)")
      fi
    fi
  fi

  printf "%-45s %-12s %-20s %-s\n" \
    "${image:0:45}" "$IN_HARBOR" "${HARBOR_DATE:-unknown}" "${DF##$SCAN_DIR/}"

  echo "${DF},${image},${IN_HARBOR},${HARBOR_DATE:-},${STALE},${SCAN_STATUS}" >> "$REPORT"
done

echo ""
echo "Total base images: ${#BASE_IMAGES[@]}"
echo "Report: $REPORT"
MISSING=$(grep ",no," "$REPORT" | wc -l || echo "0")
[ "$MISSING" -gt 0 ] && \
  echo -e "$WARN $MISSING base image(s) not found in Harbor — transfer with transfer-base-image.sh"
