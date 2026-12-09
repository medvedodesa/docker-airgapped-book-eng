#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./tekton-bundle}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
GITLAB_URL="${GITLAB_URL:-https://gitlab.internal}"
NAMESPACE="${NAMESPACE:-tekton-pipelines}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

command -v kubectl &>/dev/null || fail "kubectl not found"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

log "=== Tekton Offline Configuration ==="
log "Harbor: $HARBOR_HOST | Namespace: $NAMESPACE"

# Apply Tekton manifests (images already re-tagged to Harbor)
MANIFEST=$(find "$BUNDLE_DIR" -name "tekton-pipeline*.yaml" -o -name "release.yaml" 2>/dev/null | head -1 || true)
if [ -n "$MANIFEST" ]; then
  log "Applying Tekton manifest: $MANIFEST"
  # Patch image references to use Harbor
  sed "s|gcr.io/tekton-releases|$HARBOR_HOST/infra|g; \
       s|ghcr.io/tekton-releases|$HARBOR_HOST/infra|g" \
    "$MANIFEST" | kubectl apply -f - 2>&1 | tail -10
fi

# Create namespace for tasks
kubectl create namespace "$NAMESPACE" 2>/dev/null || true

# Configure image pull secret for Harbor
if [ -n "${HARBOR_USER:-}" ] && [ -n "${HARBOR_PASSWORD:-}" ]; then
  kubectl create secret docker-registry harbor-creds \
    --namespace="$NAMESPACE" \
    --docker-server="$HARBOR_HOST" \
    --docker-username="${HARBOR_USER:-admin}" \
    --docker-password="${HARBOR_PASSWORD}" \
    2>/dev/null || kubectl create secret docker-registry harbor-creds \
    --namespace="$NAMESPACE" \
    --docker-server="$HARBOR_HOST" \
    --docker-username="${HARBOR_USER:-admin}" \
    --docker-password="${HARBOR_PASSWORD}" \
    --dry-run=client -o yaml | kubectl apply -f -
  log "Harbor pull secret created"
fi

# Create ConfigMap pointing to internal Git (Tekton Catalog replacement)
kubectl apply -f - << EOF 2>/dev/null
apiVersion: v1
kind: ConfigMap
metadata:
  name: tekton-catalog-config
  namespace: $NAMESPACE
data:
  catalog-url: "$GITLAB_URL/infra/tekton-catalog.git"
  registry: "$HARBOR_HOST"
  git-url: "$GITLAB_URL"
EOF

# Create base ClusterTask for Docker build
kubectl apply -f - << EOF 2>/dev/null
apiVersion: tekton.dev/v1beta1
kind: ClusterTask
metadata:
  name: docker-build-push
spec:
  params:
    - name: IMAGE
      description: Harbor image reference
    - name: DOCKERFILE
      default: "./Dockerfile"
  steps:
    - name: build-push
      image: $HARBOR_HOST/infra/kaniko:latest
      args:
        - "--dockerfile=\$(params.DOCKERFILE)"
        - "--destination=\$(params.IMAGE)"
        - "--skip-tls-verify=false"
      env:
        - name: DOCKER_CONFIG
          value: /kaniko/.docker
EOF

log "Tekton base task created: docker-build-push"
log "Catalog location: $GITLAB_URL/infra/tekton-catalog.git"
echo -e "${GREEN}[PASS]${NC} Tekton configured for air-gapped operation"
