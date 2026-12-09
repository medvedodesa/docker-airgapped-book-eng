#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

TARGET_VERSION="${1:-}"
BUNDLE_DIR="${2:-./gitlab-upgrade-bundle}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/gitlab}"

usage() {
  echo "Usage: $0 <target-version> [bundle-directory]"
  echo "  target-version: e.g., 17.1.0"
  exit 1
}
[ -z "$TARGET_VERSION" ] && usage

command -v gitlab-rake &>/dev/null || { echo -e "${RED}[ERROR]${NC} GitLab not installed"; exit 1; }

echo "=== GitLab Upgrade Path Verification ==="
echo "Target: $TARGET_VERSION"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

# Get current version
CURRENT_VERSION=$(gitlab-rake gitlab:env:info 2>/dev/null | grep "GitLab version" | awk '{print $NF}' || \
                  cat /opt/gitlab/version-manifest.txt 2>/dev/null | head -1 | awk '{print $2}' || \
                  echo "unknown")
echo "Current version: $CURRENT_VERSION"
echo "Target version:  $TARGET_VERSION"

# Determine upgrade path (GitLab requires sequential major version upgrades)
get_major() { echo "${1%%.*}"; }
get_minor() { echo "${1#*.}"; echo "${1}" | cut -d. -f2; }

CURRENT_MAJOR=$(get_major "$CURRENT_VERSION")
TARGET_MAJOR=$(get_major "$TARGET_VERSION")
MAJOR_JUMP=$(( TARGET_MAJOR - CURRENT_MAJOR ))

echo ""
echo "--- Upgrade Path Analysis ---"
if [ "$MAJOR_JUMP" -gt 1 ]; then
  echo -e "$WARN Major version jump of $MAJOR_JUMP detected"
  echo "  GitLab requires upgrading one major version at a time."
  echo "  Required intermediate stops:"
  for ((v=CURRENT_MAJOR+1; v<TARGET_MAJOR; v++)); do
    echo "    → ${v}.latest (must reach latest minor/patch before upgrading major)"
    echo -e "$WARN  Stage bundle: gitlab-ce-${v}.*.*.rpm/deb required"
  done
else
  echo -e "$PASS Upgrade path: $CURRENT_VERSION → $TARGET_VERSION (same or adjacent major)"
fi

# Pre-upgrade backup check
echo ""
echo "--- Pre-Upgrade Backup Verification ---"
LATEST_BACKUP=$(find "$BACKUP_DIR" -name "*gitlab_backup.tar" 2>/dev/null | sort | tail -1 || echo "")
if [ -n "$LATEST_BACKUP" ]; then
  BACKUP_AGE=$(( ( $(date +%s) - $(stat -c %Y "$LATEST_BACKUP" 2>/dev/null || echo "0") ) / 3600 ))
  if [ "$BACKUP_AGE" -lt 24 ]; then
    echo -e "$PASS Recent backup found: $(basename "$LATEST_BACKUP") (${BACKUP_AGE}h old)"
  else
    echo -e "$WARN Latest backup is ${BACKUP_AGE}h old — create fresh backup before upgrade"
    echo -e "  Run: gitlab-backup.sh"
  fi
else
  echo -e "$FAIL No GitLab backup found in $BACKUP_DIR"
  echo "  Run: gitlab-backup.sh FIRST"
fi

# Check package bundle
echo ""
echo "--- Package Bundle Check ---"
TARGET_PKG=$(find "$BUNDLE_DIR" -name "gitlab-ce*${TARGET_VERSION}*.rpm" \
                                 -o -name "gitlab-ce*${TARGET_VERSION}*.deb" 2>/dev/null | head -1 || true)
if [ -n "$TARGET_PKG" ]; then
  echo -e "$PASS Package found: $(basename "$TARGET_PKG")"
else
  echo -e "$WARN Package for version $TARGET_VERSION not found in $BUNDLE_DIR"
  echo "  Download on internet-connected machine, transfer to enclave"
fi

# Rollback instructions
echo ""
echo "--- Rollback Plan ---"
CURRENT_PKG=$(find "$BUNDLE_DIR" -name "gitlab-ce*${CURRENT_VERSION}*.rpm" \
                                  -o -name "gitlab-ce*${CURRENT_VERSION}*.deb" 2>/dev/null | head -1 || true)
if [ -n "$CURRENT_PKG" ]; then
  echo -e "$PASS Current version package available for rollback: $(basename "$CURRENT_PKG")"
  echo "  Rollback commands:"
  echo "    1. gitlab-ctl stop"
  OS_ID=$(. /etc/os-release 2>/dev/null && echo "$ID" || echo "unknown")
  [[ "$OS_ID" =~ ^(rhel|centos|rocky)$ ]] && \
    echo "    2. rpm -Uvh --oldpackage $CURRENT_PKG" || \
    echo "    2. dpkg -i $CURRENT_PKG"
  echo "    3. gitlab-ctl reconfigure && gitlab-ctl start"
  echo "    4. gitlab-rake gitlab:backup:restore BACKUP=$(basename "$LATEST_BACKUP" 2>/dev/null | sed 's/_gitlab_backup.tar//')"
else
  echo -e "$WARN Current version package not in bundle — download before proceeding"
fi

echo ""
echo "=== Pre-Upgrade Checklist ==="
echo "  □ Fresh backup created and verified"
echo "  □ Upgrade path validated (no skipped major versions)"
echo "  □ All packages staged in $BUNDLE_DIR"
echo "  □ Rollback procedure documented"
echo "  □ Maintenance window scheduled"
echo "  □ Tested in non-production environment"
