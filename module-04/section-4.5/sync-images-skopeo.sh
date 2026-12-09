#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

MODE="${1:-}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
DEST_DIR="${DEST_DIR:-./skopeo-sync-dir}"
IMAGE_LIST="${IMAGE_LIST:-images.txt}"

usage() {
  cat << EOF
Usage: $0 <mode> [options]

Modes:
  export    Copy images from Docker registry to local directory (for air-gap transfer)
  import    Copy images from local directory to Harbor
  copy      Copy images directly from Harbor to Harbor (within enclave)
  inspect   Inspect image in Harbor without pulling

Environment variables:
  HARBOR_HOST       Target Harbor hostname (default: harbor.internal)
  HARBOR_USER       Harbor username (default: admin)
  HARBOR_PASSWORD   Harbor password
  DEST_DIR          Local sync directory (default: ./skopeo-sync-dir)
  IMAGE_LIST        File with image references for export mode (default: images.txt)
  SOURCE_HARBOR     Source Harbor for copy mode
  DEST_HARBOR       Destination Harbor for copy mode
  IMAGE_REF         Image reference for inspect mode
EOF
  exit 1
}

[ -z "$MODE" ] && usage
command -v skopeo &>/dev/null || { echo -e "${RED}[ERROR]${NC} skopeo not found"; exit 1; }

SRC_CREDS=""
DST_CREDS=""
[ -n "$HARBOR_PASSWORD" ] && SRC_CREDS="--src-creds $HARBOR_USER:$HARBOR_PASSWORD"
[ -n "$HARBOR_PASSWORD" ] && DST_CREDS="--dest-creds $HARBOR_USER:$HARBOR_PASSWORD"

case "$MODE" in
  export)
    [ ! -f "$IMAGE_LIST" ] && { echo -e "${RED}[ERROR]${NC} IMAGE_LIST not found: $IMAGE_LIST"; exit 1; }
    mkdir -p "$DEST_DIR"
    echo -e "${GREEN}[INFO]${NC} Export mode: Docker registry → local directory $DEST_DIR"

    while IFS= read -r line; do
      line="${line%%#*}"; line="${line// /}"
      [ -z "$line" ] && continue

      IMAGE_NAME=$(echo "$line" | cut -d: -f1)
      IMAGE_TAG=$(echo "$line" | cut -d: -f2)
      [ "$IMAGE_TAG" = "$IMAGE_NAME" ] && IMAGE_TAG="latest"

      DEST_SUBDIR="$DEST_DIR/$(echo "$IMAGE_NAME" | tr '/' '_')"
      mkdir -p "$DEST_SUBDIR"

      echo -e "${GREEN}[INFO]${NC} Syncing: $line → $DEST_SUBDIR"
      skopeo sync \
        --src docker --dest dir \
        $SRC_CREDS \
        --src-tls-verify=false \
        "$line" "$DEST_SUBDIR" 2>&1 || echo -e "${YELLOW}[WARN]${NC} Skopeo sync failed for $line"
    done < "$IMAGE_LIST"

    echo -e "${GREEN}[PASS]${NC} Export complete: $DEST_DIR"
    ;;

  import)
    [ ! -d "$DEST_DIR" ] && { echo -e "${RED}[ERROR]${NC} DEST_DIR not found: $DEST_DIR"; exit 1; }
    HARBOR_PROJECT="${HARBOR_PROJECT:-infra}"
    echo -e "${GREEN}[INFO]${NC} Import mode: $DEST_DIR → $HARBOR_HOST/$HARBOR_PROJECT"

    skopeo sync \
      --src dir --dest docker \
      $DST_CREDS \
      --dest-tls-verify=false \
      "$DEST_DIR" "$HARBOR_HOST/$HARBOR_PROJECT" 2>&1

    echo -e "${GREEN}[PASS]${NC} Import to Harbor complete"
    ;;

  copy)
    SOURCE_HARBOR="${SOURCE_HARBOR:-}"
    DEST_HARBOR="${DEST_HARBOR:-$HARBOR_HOST}"
    SOURCE_IMAGE="${SOURCE_IMAGE:-}"
    DEST_IMAGE="${DEST_IMAGE:-}"
    [ -z "$SOURCE_IMAGE" ] && { echo -e "${RED}[ERROR]${NC} Set SOURCE_IMAGE env var"; exit 1; }
    [ -z "$DEST_IMAGE" ] && DEST_IMAGE="$DEST_HARBOR/${SOURCE_IMAGE#*/}"

    echo -e "${GREEN}[INFO]${NC} Copy: $SOURCE_IMAGE → $DEST_IMAGE"
    skopeo copy \
      $SRC_CREDS \
      $DST_CREDS \
      --src-tls-verify=false \
      --dest-tls-verify=false \
      "docker://$SOURCE_IMAGE" "docker://$DEST_IMAGE" 2>&1

    echo -e "${GREEN}[PASS]${NC} Copy complete"
    ;;

  inspect)
    IMAGE_REF="${IMAGE_REF:-}"
    [ -z "$IMAGE_REF" ] && { echo -e "${RED}[ERROR]${NC} Set IMAGE_REF env var"; exit 1; }
    echo -e "${GREEN}[INFO]${NC} Inspecting: $IMAGE_REF"
    skopeo inspect $SRC_CREDS --tls-verify=false "docker://$IMAGE_REF" | python3 -m json.tool
    ;;

  *)
    echo -e "${RED}[ERROR]${NC} Unknown mode: $MODE"
    usage
    ;;
esac
