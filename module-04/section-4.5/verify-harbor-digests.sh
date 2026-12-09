#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
DIGEST_MANIFEST="${DIGEST_MANIFEST:-./expected-digests.txt}"
HARBOR_PROJECT="${HARBOR_PROJECT:-base}"
REPORT="digest-verification-$(date +%Y%m%d).csv"
FINDINGS=0

[ -z "$HARBOR_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set HARBOR_PASSWORD"; exit 1; }

echo "=== Harbor Base Image Digest Verification ==="
echo "Harbor: $HARBOR_HOST | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

API="https://$HARBOR_HOST/api/v2.0"
AUTH="-u $HARBOR_USER:$HARBOR_PASSWORD"
harbor_get() { curl -sk $AUTH -H "Content-Type: application/json" "$API/$1"; }

echo "image,tag,expected_digest,actual_digest,match" > "$REPORT"

# Build manifest if not exists
if [ ! -f "$DIGEST_MANIFEST" ]; then
  echo -e "$WARN Manifest not found: $DIGEST_MANIFEST — creating from current Harbor state"
  echo "# Base image digest manifest — $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$DIGEST_MANIFEST"
  echo "# format: image:tag  sha256:digest" >> "$DIGEST_MANIFEST"

  REPOS=$(harbor_get "projects/$HARBOR_PROJECT/repositories?page_size=100" | python3 -c "
import json,sys; [print(r['name']) for r in json.load(sys.stdin)]
" 2>/dev/null || echo "")

  while IFS= read -r repo; do
    [ -z "$repo" ] && continue
    ARTIFACTS=$(harbor_get "projects/$HARBOR_PROJECT/repositories/${repo#$HARBOR_PROJECT/}/artifacts?page_size=20&with_tag=true" | \
      python3 -c "
import json,sys
for a in json.load(sys.stdin):
    digest=a.get('digest','')
    for t in (a.get('tags') or []):
        print(f'{a[\"repository\"]}:{t[\"name\"]} {digest}')
" 2>/dev/null || echo "")
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      echo "$line" >> "$DIGEST_MANIFEST"
    done <<< "$ARTIFACTS"
  done <<< "$REPOS"
  echo -e "$PASS Manifest created: $DIGEST_MANIFEST"
  exit 0
fi

printf "%-50s %-20s %-s\n" "IMAGE:TAG" "EXPECTED_SHORT" "STATUS"
printf "%-50s %-20s %-s\n" "---------" "--------------" "------"

while IFS= read -r line; do
  [[ "$line" =~ ^#.*$ ]] || [ -z "$line" ] && continue
  read -r img_tag expected_digest <<< "$line"
  [ -z "$img_tag" ] || [ -z "$expected_digest" ] && continue

  IMAGE_NAME="${img_tag%:*}"
  TAG="${img_tag##*:}"
  REPO_PATH="${IMAGE_NAME#$HARBOR_HOST/}"
  PROJECT="${REPO_PATH%%/*}"
  REPO="${REPO_PATH#*/}"

  ACTUAL=$(harbor_get "projects/$PROJECT/repositories/${REPO}/artifacts?tag=$TAG&with_tag=true" | \
    python3 -c "
import json,sys
artifacts=json.load(sys.stdin)
for a in artifacts:
    for t in (a.get('tags') or []):
        if t.get('name') == '$TAG':
            print(a.get('digest',''))
            break
" 2>/dev/null | head -1 || echo "not_found")

  if [ "$ACTUAL" = "not_found" ] || [ -z "$ACTUAL" ]; then
    echo -e "$FAIL $img_tag: NOT FOUND in Harbor"
    ((FINDINGS++))
    echo "$IMAGE_NAME,$TAG,$expected_digest,not_found,NO" >> "$REPORT"
  elif [ "$ACTUAL" = "$expected_digest" ]; then
    SHORT="${expected_digest:0:20}..."
    printf "%-50s %-20s " "${img_tag:0:50}" "$SHORT"
    echo -e "$PASS MATCH"
    echo "$IMAGE_NAME,$TAG,$expected_digest,$ACTUAL,YES" >> "$REPORT"
  else
    echo -e "$FAIL $img_tag: DIGEST MISMATCH"
    echo "  Expected: $expected_digest"
    echo "  Actual:   $ACTUAL"
    ((FINDINGS++))
    echo "$IMAGE_NAME,$TAG,$expected_digest,$ACTUAL,NO" >> "$REPORT"
  fi
done < "$DIGEST_MANIFEST"

echo ""
echo "=== Summary ==="
echo "Report: $REPORT | Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
