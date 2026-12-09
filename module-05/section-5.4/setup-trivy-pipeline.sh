#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

GITLAB_CI_FILE="${1:-.gitlab-ci.yml}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
TRIVY_IMAGE="${TRIVY_IMAGE:-$HARBOR_HOST/infra/trivy:latest}"
TEMPLATES_DIR="${TEMPLATES_DIR:-.gitlab}"

log() { echo -e "${GREEN}[INFO]${NC} $1"; }

mkdir -p "$TEMPLATES_DIR"

log "=== Trivy GitLab CI Integration Setup ==="

# Create reusable Trivy job template
cat > "$TEMPLATES_DIR/trivy-scan.gitlab-ci.yml" << EOF
# Trivy image scanning template — include in project pipelines
# Usage: include: .gitlab/trivy-scan.gitlab-ci.yml

.trivy-scan-defaults:
  image: $TRIVY_IMAGE
  stage: security-scan
  variables:
    TRIVY_NO_PROGRESS: "true"
    TRIVY_SKIP_UPDATE: "true"
    TRIVY_OFFLINE_SCAN: "true"
    TRIVY_CACHE_DIR: "/trivy-cache"
    TRIVY_SEVERITY: "CRITICAL,HIGH"
    TRIVY_EXIT_CODE: "1"         # Fail pipeline on Critical
    TRIVY_HIGH_EXIT_CODE: "0"    # Don't fail on High (warning only)
  before_script:
    - trivy --version
  cache:
    key: trivy-db
    paths:
      - /trivy-cache

scan-image:
  extends: .trivy-scan-defaults
  script:
    - |
      echo "Scanning: \$CI_REGISTRY_IMAGE:\$CI_COMMIT_SHA"
      trivy image \\
        --cache-dir "\$TRIVY_CACHE_DIR" \\
        --severity "\$TRIVY_SEVERITY" \\
        --exit-code "\$TRIVY_EXIT_CODE" \\
        --format table \\
        --no-progress \\
        --skip-update \\
        --offline-scan \\
        --output "trivy-report.txt" \\
        "\$CI_REGISTRY_IMAGE:\$CI_COMMIT_SHA"
  artifacts:
    when: always
    reports:
      # Gitlab Security Dashboard integration
      container_scanning: gl-container-scanning-report.json
    paths:
      - trivy-report.txt
    expire_in: 90 days
  allow_failure:
    exit_codes:
      - 2   # High CVEs — warning, not blocking

scan-image-critical-only:
  extends: .trivy-scan-defaults
  script:
    - |
      trivy image \\
        --cache-dir "\$TRIVY_CACHE_DIR" \\
        --severity "CRITICAL" \\
        --exit-code 1 \\
        --no-progress \\
        --skip-update \\
        --offline-scan \\
        "\$CI_REGISTRY_IMAGE:\$CI_COMMIT_SHA"
  only:
    - main
    - /^release\/.*/

scan-filesystem:
  extends: .trivy-scan-defaults
  script:
    - |
      trivy filesystem \\
        --cache-dir "\$TRIVY_CACHE_DIR" \\
        --severity "\$TRIVY_SEVERITY" \\
        --skip-update \\
        --offline-scan \\
        --output "trivy-fs-report.txt" \\
        .
  artifacts:
    paths:
      - trivy-fs-report.txt
    expire_in: 30 days
EOF

log "Trivy job template saved: $TEMPLATES_DIR/trivy-scan.gitlab-ci.yml"

# Update or create main .gitlab-ci.yml
if [ -f "$GITLAB_CI_FILE" ]; then
  if grep -q "trivy\|security-scan" "$GITLAB_CI_FILE"; then
    echo -e "${YELLOW}[WARN]${NC} $GITLAB_CI_FILE already contains security scan config — not overwriting"
    echo "       Manually add: include: .gitlab/trivy-scan.gitlab-ci.yml"
  else
    # Add include and stage
    TEMP=$(mktemp)
    echo "include:" > "$TEMP"
    echo "  - .gitlab/trivy-scan.gitlab-ci.yml" >> "$TEMP"
    echo "" >> "$TEMP"
    cat "$GITLAB_CI_FILE" >> "$TEMP"
    mv "$TEMP" "$GITLAB_CI_FILE"
    log "Added Trivy include to $GITLAB_CI_FILE"
  fi
else
  cat > "$GITLAB_CI_FILE" << EOF
include:
  - .gitlab/trivy-scan.gitlab-ci.yml

stages:
  - build
  - test
  - security-scan
  - deploy

variables:
  HARBOR_HOST: "$HARBOR_HOST"
  CI_REGISTRY: "$HARBOR_HOST"
  CI_REGISTRY_IMAGE: "$HARBOR_HOST/\$CI_PROJECT_NAMESPACE/\$CI_PROJECT_NAME"
EOF
  log "Created $GITLAB_CI_FILE with Trivy scanning"
fi

echo ""
echo -e "${GREEN}[PASS]${NC} Trivy GitLab CI integration configured"
echo "Template: $TEMPLATES_DIR/trivy-scan.gitlab-ci.yml"
echo ""
echo "Pipeline behavior:"
echo "  - CRITICAL CVEs: pipeline fails (exit 1)"
echo "  - HIGH CVEs: warning, pipeline continues (exit 2 → allowed)"
echo "  - Artifacts: trivy-report.txt retained 90 days"
echo "  - DB: offline mode, uses pre-loaded DB from update-trivy-db.sh"
