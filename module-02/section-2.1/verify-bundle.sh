#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"

BUNDLE="${1:-}"
CHECKSUMS_FILE="${2:-SHA256SUMS}"
FAILURES=0

usage() {
  echo "Usage: $0 <bundle.tar.gz|directory> [SHA256SUMS]"
  echo "  Verifies all files against SHA-256 checksums."
  echo "  Exit code 0 if all pass, 1 if any mismatch."
  exit 1
}

[ -z "$BUNDLE" ] && usage

WORK_DIR=""
CLEANUP=0

if [ -d "$BUNDLE" ]; then
  WORK_DIR="$BUNDLE"
elif [ -f "$BUNDLE" ]; then
  WORK_DIR=$(mktemp -d)
  CLEANUP=1
  echo -e "${YELLOW}[INFO]${NC} Extracting $BUNDLE..."
  tar -xzf "$BUNDLE" -C "$WORK_DIR"
  # If archive contains a single top-level directory, descend into it
  SUBDIRS=$(ls "$WORK_DIR" | wc -l)
  if [ "$SUBDIRS" -eq 1 ]; then
    SUBDIR=$(ls "$WORK_DIR")
    WORK_DIR="$WORK_DIR/$SUBDIR"
  fi
else
  echo -e "${RED}[ERROR]${NC} Bundle not found: $BUNDLE"
  exit 1
fi

[ "$CLEANUP" -eq 1 ] && trap 'rm -rf "$(dirname "$WORK_DIR")"' EXIT

CHECKSUMS_PATH="$WORK_DIR/$CHECKSUMS_FILE"
if [ ! -f "$CHECKSUMS_PATH" ]; then
  echo -e "${RED}[ERROR]${NC} SHA256SUMS file not found at: $CHECKSUMS_PATH"
  exit 1
fi

echo -e "${GREEN}=== Bundle Integrity Verification ===${NC}"
echo "Bundle:    $BUNDLE"
echo "Checksums: $CHECKSUMS_PATH"
echo "Date:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

FILE_COUNT=0
while IFS= read -r line; do
  [ -z "$line" ] && continue
  EXPECTED_HASH=$(echo "$line" | awk '{print $1}')
  FILENAME=$(echo "$line" | awk '{print $2}' | sed 's|^\./||')
  FILEPATH="$WORK_DIR/$FILENAME"

  if [ ! -f "$FILEPATH" ]; then
    echo -e "$FAIL $FILENAME — FILE NOT FOUND"
    ((FAILURES++))
    continue
  fi

  ACTUAL_HASH=$(sha256sum "$FILEPATH" | awk '{print $1}')
  if [ "$ACTUAL_HASH" = "$EXPECTED_HASH" ]; then
    echo -e "$PASS $FILENAME"
  else
    echo -e "$FAIL $FILENAME"
    echo "       Expected: $EXPECTED_HASH"
    echo "       Actual:   $ACTUAL_HASH"
    ((FAILURES++))
  fi
  ((FILE_COUNT++))
done < "$CHECKSUMS_PATH"

echo ""
echo "=== Result ==="
echo "Files checked: $FILE_COUNT"
if [ "$FAILURES" -eq 0 ]; then
  echo -e "$PASS All $FILE_COUNT files verified — bundle integrity confirmed"
  echo -e "     C-1.4-2 / C-2.1-3: PASS"
  exit 0
else
  echo -e "$FAIL $FAILURES of $FILE_COUNT files failed verification"
  echo "     Do NOT install from this bundle. Transfer corrupted or tampered."
  exit 1
fi
