#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
OUTPUT_FILE="image-inventory-$(date +%Y%m%d).csv"
FILTER_LATEST="${FILTER_LATEST:-false}"

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD env var"; exit 1; }

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
CURL="curl -sk $AUTH -H 'Content-Type: application/json'"

harbor_get() {
  curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"
}

echo -e "${GREEN}[INFO]${NC} Harbor Image Inventory"
echo -e "${GREEN}[INFO]${NC} Harbor: $HARBOR_HOST"
echo -e "${GREEN}[INFO]${NC} Output: $OUTPUT_FILE"

# Write CSV header
echo "project,repository,tag,digest_short,push_time,size_mb,has_cve_critical" > "$OUTPUT_FILE"

# Get all projects
PROJECTS=$(harbor_get "projects?page_size=100" | python3 -c "
import json, sys
projects = json.load(sys.stdin)
for p in projects:
    print(p['name'])
" 2>/dev/null || echo "")

if [ -z "$PROJECTS" ]; then
  echo -e "${YELLOW}[WARN]${NC} No projects found or Harbor API unreachable"
  exit 1
fi

TOTAL_IMAGES=0
LATEST_COUNT=0

while IFS= read -r project; do
  [ -z "$project" ] && continue
  echo -e "${GREEN}[INFO]${NC} Scanning project: $project"

  # Get repositories in project
  REPOS=$(harbor_get "projects/$project/repositories?page_size=100" | python3 -c "
import json, sys
repos = json.load(sys.stdin)
if isinstance(repos, list):
    for r in repos:
        print(r.get('name',''))
" 2>/dev/null || echo "")

  while IFS= read -r repo; do
    [ -z "$repo" ] && continue
    REPO_NAME="${repo#$project/}"

    # Get artifacts (tags) for this repository
    ARTIFACTS=$(harbor_get "projects/$project/repositories/$REPO_NAME/artifacts?page_size=100&with_tag=true&with_scan_overview=true" | python3 -c "
import json, sys
artifacts = json.load(sys.stdin)
if isinstance(artifacts, list):
    for a in artifacts:
        digest = a.get('digest', '')[:19]
        size_mb = round(a.get('size', 0) / 1024 / 1024, 1)
        push_time = a.get('push_time', '')
        scan = a.get('scan_overview', {})
        has_critical = 'yes' if any(
            v.get('summary', {}).get('fixable', 0) > 0
            for v in scan.values()
        ) else 'no'
        tags = a.get('tags') or []
        for t in tags:
            tag_name = t.get('name', 'untagged')
            print(f'{digest},{size_mb},{push_time},{has_critical},{tag_name}')
" 2>/dev/null || echo "")

    while IFS= read -r artifact_line; do
      [ -z "$artifact_line" ] && continue
      IFS=',' read -r digest size_mb push_time has_critical tag_name <<< "$artifact_line"

      if [ "$FILTER_LATEST" = "true" ] && [ "$tag_name" != "latest" ]; then
        continue
      fi

      echo "$project,$repo,$tag_name,$digest,$push_time,$size_mb,$has_critical" >> "$OUTPUT_FILE"
      ((TOTAL_IMAGES++))
      [ "$tag_name" = "latest" ] && ((LATEST_COUNT++))
    done <<< "$ARTIFACTS"
  done <<< "$REPOS"
done <<< "$PROJECTS"

echo ""
echo -e "${GREEN}=== Inventory Complete ===${NC}"
echo "Total images: $TOTAL_IMAGES"
echo "Images with 'latest' tag: $LATEST_COUNT"
echo "Report: $OUTPUT_FILE"
echo ""
[ "$LATEST_COUNT" -gt 0 ] && \
  echo -e "${YELLOW}[WARN]${NC} C-2.4-2: $LATEST_COUNT image(s) tagged 'latest' in production projects — use explicit version tags"
