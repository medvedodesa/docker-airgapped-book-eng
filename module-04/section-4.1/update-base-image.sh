#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
GITLAB_URL="${GITLAB_URL:-https://gitlab.internal}"
GITLAB_TOKEN="${GITLAB_TOKEN:-}"
OLD_IMAGE="${1:-}"
NEW_IMAGE="${2:-}"
DEPENDENT_PROJECTS="${DEPENDENT_PROJECTS:-}"

usage() {
  echo "Usage: $0 <old-image-ref> <new-image-ref>"
  echo "  DEPENDENT_PROJECTS: comma-separated GitLab project IDs to trigger rebuild"
  exit 1
}
[ -z "$OLD_IMAGE" ] || [ -z "$NEW_IMAGE" ] && usage

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

log "=== Base Image Update ==="
log "Old: $OLD_IMAGE → New: $NEW_IMAGE"

# Verify new image is in Harbor
HARBOR_API="https://$HARBOR_HOST/api/v2.0"
IMG_PATH=$(echo "${NEW_IMAGE#$HARBOR_HOST/}" | cut -d: -f1)
TAG="${NEW_IMAGE##*:}"
[ "$TAG" = "${NEW_IMAGE}" ] && TAG="latest"

if [ -n "$HARBOR_PASSWORD" ]; then
  HTTP=$(curl -sk -u "$HARBOR_USER:$HARBOR_PASSWORD" -o /dev/null -w "%{http_code}" \
    "$HARBOR_API/projects/${IMG_PATH%%/*}/repositories/${IMG_PATH#*/}/artifacts?tag=$TAG" 2>/dev/null || echo "000")
  if [[ "$HTTP" =~ ^2 ]]; then
    log "New image verified in Harbor: $NEW_IMAGE"
  else
    fail "New image not found in Harbor: $NEW_IMAGE (HTTP $HTTP)"
  fi
fi

# Trigger rebuild pipelines for dependent projects
if [ -n "$DEPENDENT_PROJECTS" ] && [ -n "$GITLAB_TOKEN" ]; then
  log ""
  log "Triggering dependent image rebuilds..."
  IFS=',' read -ra PROJECTS <<< "$DEPENDENT_PROJECTS"

  for project_id in "${PROJECTS[@]}"; do
    project_id="${project_id// /}"
    TRIGGER_RESULT=$(curl -sk -X POST \
      -H "PRIVATE-TOKEN: $GITLAB_TOKEN" \
      -H "Content-Type: application/json" \
      -d "{\"ref\": \"main\", \"variables\": [{\"key\": \"BASE_IMAGE_UPDATED\", \"value\": \"$NEW_IMAGE\"}]}" \
      "$GITLAB_URL/api/v4/projects/$project_id/pipeline" 2>/dev/null || echo "{}")

    PIPELINE_ID=$(echo "$TRIGGER_RESULT" | python3 -c "
import json,sys; d=json.load(sys.stdin); print(d.get('id',''))
" 2>/dev/null || echo "")

    if [ -n "$PIPELINE_ID" ]; then
      echo -e "${GREEN}[PASS]${NC} Project $project_id: pipeline #$PIPELINE_ID triggered"
    else
      echo -e "${YELLOW}[WARN]${NC} Project $project_id: could not trigger pipeline"
    fi
  done
else
  log "No dependent projects configured — trigger rebuilds manually"
  echo -e "${YELLOW}[INFO]${NC} Update FROM instruction in downstream Dockerfiles:"
  echo "  FROM $OLD_IMAGE → FROM $NEW_IMAGE"
fi

# Log the update
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) BASE_IMAGE_UPDATED old=$OLD_IMAGE new=$NEW_IMAGE triggered=${DEPENDENT_PROJECTS:-none}" \
  >> /var/log/base-image-updates.log 2>/dev/null || true

echo ""
echo -e "${GREEN}[PASS]${NC} Base image update complete"
echo "New base image: $NEW_IMAGE"
