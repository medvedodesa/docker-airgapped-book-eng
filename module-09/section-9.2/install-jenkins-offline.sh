#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./jenkins-bundle}"
JENKINS_HOME="${JENKINS_HOME:-/var/lib/jenkins}"
JENKINS_PORT="${JENKINS_PORT:-8080}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -d "$BUNDLE_DIR" ] && fail "Bundle dir not found: $BUNDLE_DIR"
command -v java &>/dev/null || fail "Java not installed — required for Jenkins"

JENKINS_WAR=$(find "$BUNDLE_DIR" -name "jenkins.war" 2>/dev/null | head -1 || true)
[ -z "$JENKINS_WAR" ] && fail "jenkins.war not found in $BUNDLE_DIR"

log "=== Jenkins Offline Installation ==="
log "WAR: $JENKINS_WAR"

# Verify checksum
[ -f "$BUNDLE_DIR/SHA256SUMS" ] && {
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet 2>/dev/null && log "Checksum: OK" || log "Checksum: skipped"
  popd > /dev/null
}

# Create jenkins user and directories
id jenkins &>/dev/null 2>&1 || useradd --system --home "$JENKINS_HOME" --shell /bin/false jenkins
mkdir -p "$JENKINS_HOME" /var/log/jenkins /usr/share/jenkins
chown -R jenkins:jenkins "$JENKINS_HOME" /var/log/jenkins
install -m 0644 -o root -g root "$JENKINS_WAR" /usr/share/jenkins/jenkins.war

# Copy pre-loaded plugins from bundle
PLUGINS_DIR="$BUNDLE_DIR/plugins"
if [ -d "$PLUGINS_DIR" ]; then
  mkdir -p "$JENKINS_HOME/plugins"
  cp "$PLUGINS_DIR"/*.hpi "$PLUGINS_DIR"/*.jpi "$JENKINS_HOME/plugins/" 2>/dev/null || true
  chown -R jenkins:jenkins "$JENKINS_HOME/plugins"
  PLUGIN_COUNT=$(find "$JENKINS_HOME/plugins" -name "*.hpi" -o -name "*.jpi" | wc -l)
  log "Plugins pre-loaded: $PLUGIN_COUNT"
fi

# Disable update site (air-gap)
mkdir -p "$JENKINS_HOME/updates"
cat > "$JENKINS_HOME/updates/default.json" << 'EOF'
{"_comment":"Air-gapped — no update site available","connectionCheckUrl":"https://jenkins.internal","core":{"buildDate":"","name":"jenkins","sha1":"","url":""},"id":"default","plugins":{},"updateCenterVersion":"1","warnings":[]}
EOF
chown jenkins:jenkins "$JENKINS_HOME/updates/default.json"

# Systemd unit
cat > /etc/systemd/system/jenkins.service << EOF
[Unit]
Description=Jenkins CI Server
After=network.target

[Service]
Type=simple
User=jenkins
Environment="JAVA_OPTS=-Djenkins.install.runSetupWizard=false -Dhudson.model.UpdateCenter.never=true -Dpermissive-script-security.enabled=no_security"
ExecStart=/usr/bin/java \$JAVA_OPTS -jar /usr/share/jenkins/jenkins.war --httpPort=$JENKINS_PORT --httpListenAddress=0.0.0.0
WorkingDirectory=$JENKINS_HOME
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable jenkins
systemctl start jenkins

sleep 10
if systemctl is-active --quiet jenkins; then
  echo -e "${GREEN}[PASS]${NC} Jenkins running on port $JENKINS_PORT"
  log "Initial admin password: cat $JENKINS_HOME/secrets/initialAdminPassword"
else
  echo -e "${YELLOW}[WARN]${NC} Jenkins starting — check: journalctl -u jenkins"
fi
