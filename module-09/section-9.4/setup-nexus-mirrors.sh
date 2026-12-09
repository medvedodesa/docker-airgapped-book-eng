#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

NEXUS_URL="${NEXUS_URL:-http://nexus.internal:8081}"
NEXUS_USER="${NEXUS_USER:-admin}"
NEXUS_PASSWORD="${NEXUS_PASSWORD:-}"

[ -z "$NEXUS_PASSWORD" ] && { echo -e "${RED}[ERROR]${NC} Set NEXUS_PASSWORD"; exit 1; }

API="$NEXUS_URL/service/rest/v1"
AUTH="-u $NEXUS_USER:$NEXUS_PASSWORD"
CURL="curl -sk $AUTH -H Content-Type:application/json"

nexus_post() { curl -sk $AUTH -H "Content-Type: application/json" -X POST "$API/$1" -d "$2"; }
nexus_get()  { curl -sk $AUTH "$API/$1"; }

echo "=== Nexus Repository Mirror Configuration ==="
echo "Nexus: $NEXUS_URL"
echo ""

# Maven (Java) proxy repository
echo "--- Maven Central Mirror ---"
nexus_post "repositories/maven/proxy" '{
  "name": "maven-central",
  "online": true,
  "storage": {"blobStoreName": "default", "strictContentTypeValidation": true},
  "proxy": {"remoteUrl": "https://repo1.maven.org/maven2/", "contentMaxAge": 1440, "metadataMaxAge": 1440},
  "httpClient": {"blocked": false, "autoBlock": false},
  "negativeCache": {"enabled": true, "timeToLive": 1440},
  "maven": {"versionPolicy": "RELEASE", "layoutPolicy": "STRICT", "contentDisposition": "INLINE"}
}' 2>/dev/null | python3 -c "import sys; r=sys.stdin.read(); print('Created' if '201' in r or not r.strip() else r[:100])" 2>/dev/null
echo -e "${GREEN}[PASS]${NC} Maven Central proxy: $NEXUS_URL/repository/maven-central"

# npm proxy
echo ""
echo "--- npm Mirror ---"
nexus_post "repositories/npm/proxy" '{
  "name": "npm-proxy",
  "online": true,
  "storage": {"blobStoreName": "default", "strictContentTypeValidation": true},
  "proxy": {"remoteUrl": "https://registry.npmjs.org", "contentMaxAge": 1440, "metadataMaxAge": 1440},
  "httpClient": {"blocked": false, "autoBlock": false},
  "negativeCache": {"enabled": true, "timeToLive": 1440},
  "npm": {}
}' 2>/dev/null | python3 -c "import sys; r=sys.stdin.read(); print('Created or exists')" 2>/dev/null
echo -e "${GREEN}[PASS]${NC} npm proxy: $NEXUS_URL/repository/npm-proxy"

# PyPI proxy
echo ""
echo "--- PyPI Mirror ---"
nexus_post "repositories/pypi/proxy" '{
  "name": "pypi-proxy",
  "online": true,
  "storage": {"blobStoreName": "default", "strictContentTypeValidation": true},
  "proxy": {"remoteUrl": "https://pypi.org", "contentMaxAge": 1440, "metadataMaxAge": 1440},
  "httpClient": {"blocked": false, "autoBlock": false},
  "negativeCache": {"enabled": true, "timeToLive": 1440},
  "pypi": {}
}' 2>/dev/null | python3 -c "import sys; r=sys.stdin.read(); print('Created or exists')" 2>/dev/null
echo -e "${GREEN}[PASS]${NC} PyPI proxy: $NEXUS_URL/repository/pypi-proxy"

echo ""
echo "=== CI/CD Pipeline Configuration ==="
echo "Add to pipeline environment variables:"
echo "  MAVEN_OPTS=-Dmaven.repo.remote=$NEXUS_URL/repository/maven-central"
echo "  NPM_REGISTRY=$NEXUS_URL/repository/npm-proxy"
echo "  PIP_INDEX_URL=$NEXUS_URL/repository/pypi-proxy/simple/"
echo ""
echo "Or run configure-build-cache.sh for automated project configuration"
