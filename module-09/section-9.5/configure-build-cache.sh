#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

NEXUS_URL="${NEXUS_URL:-http://nexus.internal:8081}"
PROJECT_DIR="${PROJECT_DIR:-.}"

echo "=== Build Cache Configuration for Air-Gapped Pipeline ==="
echo "Nexus: $NEXUS_URL"
echo "Project: $PROJECT_DIR"
echo ""

# Maven — settings.xml
if [ -f "$PROJECT_DIR/pom.xml" ]; then
  echo "--- Maven ---"
  mkdir -p "$PROJECT_DIR/.mvn"
  cat > "$PROJECT_DIR/.mvn/settings.xml" << EOF
<settings>
  <mirrors>
    <mirror>
      <id>nexus-central</id>
      <mirrorOf>central</mirrorOf>
      <url>$NEXUS_URL/repository/maven-central/</url>
    </mirror>
    <mirror>
      <id>nexus-all</id>
      <mirrorOf>*</mirrorOf>
      <url>$NEXUS_URL/repository/maven-public/</url>
    </mirror>
  </mirrors>
  <profiles>
    <profile>
      <id>airgap</id>
      <activation><activeByDefault>true</activeByDefault></activation>
      <properties>
        <altDeploymentRepository>nexus::default::$NEXUS_URL/repository/maven-releases/</altDeploymentRepository>
      </properties>
    </profile>
  </profiles>
</settings>
EOF
  echo -e "${GREEN}[PASS]${NC} Maven: .mvn/settings.xml → $NEXUS_URL/repository/maven-central"
fi

# npm — .npmrc
if [ -f "$PROJECT_DIR/package.json" ]; then
  echo "--- npm ---"
  cat > "$PROJECT_DIR/.npmrc" << EOF
registry=$NEXUS_URL/repository/npm-proxy/
strict-ssl=true
cafile=/etc/ssl/certs/nexus-ca.crt
EOF
  echo -e "${GREEN}[PASS]${NC} npm: .npmrc → $NEXUS_URL/repository/npm-proxy"
fi

# pip — pip.conf
if [ -f "$PROJECT_DIR/requirements.txt" ] || [ -f "$PROJECT_DIR/setup.py" ] || [ -f "$PROJECT_DIR/pyproject.toml" ]; then
  echo "--- pip ---"
  mkdir -p "$PROJECT_DIR"
  cat > "$PROJECT_DIR/pip.conf" << EOF
[global]
index-url = $NEXUS_URL/repository/pypi-proxy/simple/
trusted-host = nexus.internal
EOF
  echo -e "${GREEN}[PASS]${NC} pip: pip.conf → $NEXUS_URL/repository/pypi-proxy"
fi

# GitLab CI global variables template
cat > "$PROJECT_DIR/.gitlab-ci-cache.yml" << EOF
# Include in .gitlab-ci.yml: include: .gitlab-ci-cache.yml
variables:
  MAVEN_OPTS: "-Dmaven.repo.local=.m2 -Dsettings=.mvn/settings.xml"
  NPM_CONFIG_REGISTRY: "$NEXUS_URL/repository/npm-proxy/"
  PIP_INDEX_URL: "$NEXUS_URL/repository/pypi-proxy/simple/"
  PIP_TRUSTED_HOST: "nexus.internal"
  GRADLE_USER_HOME: ".gradle"

cache:
  paths:
    - .m2/
    - .npm/
    - .cache/pip/
    - .gradle/
  key: "\${CI_COMMIT_REF_SLUG}-deps"
EOF

echo ""
echo -e "${GREEN}[PASS]${NC} Build cache configured for Maven, npm, pip"
echo "Include .gitlab-ci-cache.yml in your pipeline for CI/CD cache"
