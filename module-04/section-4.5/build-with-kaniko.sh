#!/usr/bin/env bash
# GitLab CI job template for Kaniko image builds
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
IMAGE_NAME="${IMAGE_NAME:-$CI_REGISTRY_IMAGE}"
IMAGE_TAG="${IMAGE_TAG:-${CI_COMMIT_SHA:-latest}}"
DOCKERFILE="${DOCKERFILE:-Dockerfile}"
CONTEXT="${CONTEXT:-.}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
HARBOR_USER="${HARBOR_USER:-$CI_REGISTRY_USER}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-$CI_REGISTRY_PASSWORD}"

echo -e "${GREEN}[INFO]${NC} Kaniko build template for GitLab CI"
echo ""

# This script generates the .gitlab-ci.yml Kaniko job config
cat > kaniko-build-job.yml << EOF
# Kaniko build job — add to your .gitlab-ci.yml
# Requires: harbor.internal/infra/kaniko:latest in Harbor

build-image:
  image:
    name: $HARBOR_HOST/infra/kaniko:debug
    entrypoint: [""]
  stage: build
  variables:
    HARBOR_HOST: "$HARBOR_HOST"
  script:
    # Configure Harbor authentication for Kaniko
    - mkdir -p /kaniko/.docker
    - echo "{\"auths\":{\"$HARBOR_HOST\":{\"auth\":\"\$(echo -n \${CI_REGISTRY_USER}:\${CI_REGISTRY_PASSWORD} | base64)\"}}}" > /kaniko/.docker/config.json
    # Build and push (no Docker daemon needed)
    - /kaniko/executor
        --context=\${CI_PROJECT_DIR}
        --dockerfile=\${CI_PROJECT_DIR}/Dockerfile
        --destination=$HARBOR_HOST/\${CI_PROJECT_NAMESPACE}/\${CI_PROJECT_NAME}:\${CI_COMMIT_SHA}
        --destination=$HARBOR_HOST/\${CI_PROJECT_NAMESPACE}/\${CI_PROJECT_NAME}:\${CI_COMMIT_REF_SLUG}
        --cache=true
        --cache-repo=$HARBOR_HOST/cache/\${CI_PROJECT_PATH}
        --skip-tls-verify=false
        --registry-certificate=$HARBOR_HOST=/etc/ssl/certs/harbor-ca.crt
        # Never pull from external registries
        --insecure=false
  only:
    - main
    - /^release\/.*/
    - merge_requests

build-image-with-secret:
  image:
    name: $HARBOR_HOST/infra/kaniko:debug
    entrypoint: [""]
  stage: build
  script:
    # Fetch build secret from Vault CI AppRole
    - VAULT_TOKEN=\$(vault write -format=json auth/approle/login
        role_id="\$VAULT_ROLE_ID" secret_id="\$VAULT_SECRET_ID" |
        python3 -c "import json,sys; print(json.load(sys.stdin)['auth']['client_token'])")
    - export BUILD_SECRET=\$(vault kv get -field=npm_token secret/ci/npm)
    # Pass secret via build arg (arg value NOT captured in layers with kaniko)
    - /kaniko/executor
        --context=\${CI_PROJECT_DIR}
        --dockerfile=\${CI_PROJECT_DIR}/Dockerfile
        --build-arg NPM_TOKEN=\$BUILD_SECRET
        --destination=$HARBOR_HOST/\${CI_PROJECT_NAMESPACE}/\${CI_PROJECT_NAME}:\${CI_COMMIT_SHA}
EOF

echo -e "${GREEN}[PASS]${NC} Kaniko job template: kaniko-build-job.yml"
echo ""
echo -e "${YELLOW}[NOTE]${NC} Required Harbor images:"
echo "  $HARBOR_HOST/infra/kaniko:debug  (from gcr.io/kaniko-project/executor:debug)"
echo ""
echo "Add to .gitlab-ci.yml: include: kaniko-build-job.yml"
