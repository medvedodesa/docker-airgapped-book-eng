# Docker in Air-Gapped Environments — Companion Scripts

Companion scripts for the book **Docker in Air-Gapped Environments: Offline Installation, Security, and Compliance** by Mikhail Shmarov.

Every script belongs to a specific section of the book. The directory layout mirrors the book's module and section numbering: `module-NN/section-N.N/`.

---

## Usage

All scripts are standalone Bash (`bash 4+`) written for RHEL 8/9 and Ubuntu 20.04+ hosts.

```bash
bash <script-name>.sh
```

Most scripts print results as `[PASS]` / `[WARN]` / `[FAIL]` and exit with code `1` on critical findings, so they can be used as gates in CI/CD pipelines. Many of them produce evidence artifacts for the compliance controls (C-blocks) described in the book. Common environment variables (`HARBOR_HOST`, `VAULT_ADDR`, `PROMETHEUS_URL` and others) are listed in Appendix C of the book.

Read a script before running it on a production host, and run it in a test environment first.

---

## Structure


### Module 1 — Air-Gap Fundamentals


**section-1.1** — What Is an Air-Gapped Environment

- `check-isolation.sh` — Verifies absence of routes to external networks and active external connections. Checks routing table, established connections, DNS resolvers, and listening services. Generates dated report artifact for C-1.1-1.
- `check-vlan-vs-airgap.sh` — Analyzes host network configuration for indicators of VLAN isolation vs. physical air gap. Checks 802.1Q interfaces, physical NIC count, bridging, and virtualization layer. Reports isolation type with evidence.

**section-1.2** — Architecture of Isolated Container Environments

- `check-network-isolation.sh` — Verifies actual host isolation from external networks: routes, DNS resolution, TCP connectivity, ICMP reachability, firewall rules.
- `infrastructure-assessment.sh` — Evaluates infrastructure readiness against deployment checklist: RAM, CPU, disk, OS version, NTP, hostname, port availability. Outputs PASS/WARN/FAIL per item.
- `prepare-initial-bundle.sh` — Prepares and validates the initial transfer package: copies source files, generates SHA256SUMS, creates manifest.json, packages as tar.gz.

**section-1.3** — Infrastructure Planning

- `check-ip-conflicts.sh` — Checks for Docker IP range conflicts with existing host routes. Reads daemon.json bip and default-address-pools settings, compares against routing table.
- `check-ntp-sync.sh` — Verifies time synchronization via chrony, timedatectl, or ntpd. Reports clock skew, NTP source, and stratum. Checks ≤1s skew criterion for C-1.3-3.
- `storage-calculator.sh` — Interactive storage capacity calculation for all infrastructure components. Prompts for environment parameters, outputs required storage per component and total with 30% buffer.

**section-1.4** — Deployment Preparation

- `prepare-transfer-bundle.sh` — Assembles the transfer bundle on the internet-connected machine: generates SHA256SUMS, manifest with metadata, packages as dated tar.gz.
- `save-environment-snapshot.sh` — Records versions of all installed components as a CM-6 configuration baseline: kernel, Docker, containerd, runc, SELinux status, key sysctl values, disk layout.
- `system-readiness-check.sh` — Checks kernel version (≥4.0, recommends ≥5.4), filesystem type (XFS ftype=1 or ext4), kernel modules, sysctl parameters, disk layout, and FIPS mode before Docker installation.
- `verify-bundle.sh` — Verifies transfer bundle integrity against SHA-256 checksums. Exit 0 only if all files pass. Used at both ends of the transfer.
- `sysctl-docker.conf` — Ready-to-use kernel parameters file for Docker hosts (`/etc/sysctl.d/`)

### Module 2 — Offline Docker Installation


**section-2.1** — Preparing for Docker Installation

- `check-version-compatibility.sh` — Checks compatibility between docker-ce and containerd.io versions. Validates against a known compatibility matrix. Compares source OS version against target.
- `download-docker-offline.sh` — Downloads Docker CE packages with full dependency resolution (DNF --downloadonly or apt-get download). Computes SHA-256 per file. Produces bundle with versions-manifest.txt.
- `verify-bundle.sh` — Verifies transfer bundle integrity (shared with section 1.4).

**section-2.2** — Installing Docker

- `install-docker-binary.sh` — Installs Docker from binary archive (no package manager). Creates directories, generates systemd units for docker.service and containerd.service.
- `install-docker-deb.sh` — Full Docker installation on Ubuntu/Debian. Installs in correct order (containerd.io → docker-ce-cli → docker-ce → plugins), starts service, runs test container.
- `install-docker-rpm.sh` — Docker installation on RHEL/CentOS. Checks for container-selinux, fixes ip_forward disabled by STIG, installs in correct order.
- `verify-installation.sh` — Comprehensive post-installation verification: component versions vs. manifest, storage driver, SELinux/AppArmor status, socket permissions, test container. Saves to log file.

**section-2.3** — Docker Daemon Configuration

- `apply-daemon-config.sh` — Applies daemon.json with validation (JSON syntax + dockerd --validate), backup of existing config, graceful daemon restart, post-restart verification.
- `check-daemon-config.sh` — Audits /etc/docker/daemon.json: log driver, storage driver, insecure-registries (security finding), live-restore, userns-remap, bip, address-pools.
- `daemon.json` — Reference `daemon.json` for an air-gapped Docker host

**section-2.4** — Transferring Images into the Air-Gapped Environment

- `export-images.sh` — Exports a set of images from a list file into a dated archive with SHA-256 checksums. Optimizes shared layers by saving all images in one tar.
- `image-inventory.sh` — Inventories all images in Harbor via API v2. Queries projects → repositories → artifacts. Outputs CSV with image, tag, push date, size. Flags latest tags.
- `import-images.sh` — Imports images with SHA-256 verification, loads via docker load, tags and pushes to Harbor, verifies push.
- `sync-images-skopeo.sh` — Skopeo-based synchronization in four modes: export (Docker → dir), import (dir → Harbor), copy (Harbor → Harbor), inspect.

**section-2.5** — Updating Docker Engine in Production

- `update-docker-rolling.sh` — Sequential Docker Engine update across multiple hosts via SSH. Drains containers, transfers bundle, installs in order, restarts daemon, verifies health. Stops on first failure.

### Module 3 — Harbor — The Air-Gapped Container Registry


**section-3.1** — The Container Registry in an Air-Gapped Environment

- `backup-all.sh` — (Harbor instance) PostgreSQL dump via Docker container, blob storage tar.gz, with SHA-256 checksums and audit log entry.
- `harbor-health-check.sh` — Verifies all Harbor component status via /api/v2.0/health. Checks core, portal, registry, registryctl, jobservice, database, redis, trivy.
- `harbor-metrics-setup.sh` — Configures Harbor metrics scraping in Prometheus. Updates harbor.yml, Prometheus scrape config, creates Alertmanager rules for storage and replication alerts.
- `harbor-requirements-check.sh` — Checks host compliance with Harbor hardware requirements: RAM, disk, Docker version, docker-compose, ports, FQDN, DNS resolution.
- `harbor-storage-report.sh` — Reports blob storage utilization from Harbor API. Warns at 80%, alerts at 90%. Shows per-project repo counts and host filesystem usage.

**section-3.2** — Installing Harbor in an Air-Gapped Environment

- `configure-docker-for-harbor.sh` — Configures Docker hosts to trust Harbor CA: copies cert to /etc/docker/certs.d/, system trust store, tests docker login.
- `configure-harbor-ha.sh` — Configures two Harbor instances in active-standby: shared NFS storage, replication policy primary → standby.
- `download-harbor-offline.sh` — Downloads Harbor offline installer from GitHub Releases with GPG signature and SHA-256 verification. Packages for transfer.
- `generate-harbor-certs.sh` — Creates temporary self-signed TLS certificate (root CA + server cert with SAN). Documents expiry and replacement plan for Vault PKI.
- `install-harbor.sh` — Installs Harbor: prerequisite checks, harbor.yml configuration, prepare script, install.sh, waits for health.
- `verify-harbor-install.sh` — Three-level Harbor verification: Level 1 (containers running), Level 2 (API health), Level 3 (docker pull test).

**section-3.3** — Harbor Configuration: Projects, RBAC, and Policies

- `audit-harbor-access.sh` — Reports access rights for all users across all projects. Flags Docker host accounts above Guest, ProjectAdmin accounts, robot accounts with excessive privileges.
- `check-robot-account-activity.sh` — Reports Robot Account expiration status. Flags expired tokens, tokens expiring within 14 days, and tokens with TTL exceeding policy (>90 days).
- `configure-scanning-policy.sh` — Configures Trivy scanner as default, enables auto-scan on push, sets block policy to prevent pull of Critical CVE images per project.
- `create-robot-account.sh` — Creates a Harbor Robot Account scoped to a project with 90-day expiration. Stores token in Vault via KV v2.
- `setup-harbor-projects.sh` — Creates project structure (infra, base, app, library) via Harbor API with vulnerability block policy, content trust, and retention policies.

**section-3.4** — Replication Between Harbor Instances

- `check-replication-status.sh` — Monitors all replication job executions. Flags Failed status and In-Progress jobs running longer than 1 hour.
- `replication-audit-report.sh` — Produces a configurable-period replication history report as CSV: date, policy, image, source, destination, status, duration.
- `setup-replication.sh` — Creates registry endpoint and replication policy via Harbor API: source project → destination project, event-based trigger, initial sync.

**section-3.5** — Integrating Harbor with LDAP and Active Directory

- `configure-harbor-ldap.sh` — Configures LDAP authentication via Harbor API: auth_mode, LDAP URL, base DN, bind credentials, group sync. Tests connection.
- `revoke-user-access.sh` — Immediately terminates all access for a user: removes from all projects, disables robot accounts, disables user. Supports --dry-run.
- `sync-ldap-groups.sh` — Triggers Harbor LDAP group import, lists synchronized groups, verifies group-to-project-role mappings.
- `test-harbor-ldap-login.sh` — Tests LDAP user login via Harbor API and docker login. Generates artifact for C-3.5-1.

### Module 4 — Building Container Images for Air-Gapped Environments


**section-4.1** — Base Image Strategy in an Air-Gapped Enclave

- `inventory-base-images.sh` — Inventories FROM statements in all Dockerfiles, checks image presence and update dates in Harbor. Flags images missing from Harbor.
- `transfer-base-image.sh` — Two-mode: bundle (internet) pulls and packages image; load (air-gapped) verifies digest, mandatory Trivy scan, push to Harbor.
- `update-base-image.sh` — Updates a base image in Harbor, triggers dependent image rebuild pipelines via GitLab CI API.

**section-4.2** — Writing Dockerfiles for an Air-Gapped Environment

- `build-with-secrets.sh` — Demonstrates Docker BuildKit secret mount pattern. Verifies no secrets captured in image layer history.
- `lint-dockerfile.sh` — Runs Hadolint with corporate rule file. (Shared with §5.2.)
- `dockerignore-template` — `.dockerignore` template that keeps secrets and noise out of the build context

**section-4.3** — Multi-Stage Builds

- `compare-image-sizes.sh` — Compares image sizes before and after switching to multi-stage builds. Layer-by-layer breakdown. Dockerfile stage count analysis.
- `Dockerfile.go-scratch` — Multi-stage Go build with a `scratch` runtime image
- `Dockerfile.java-multistage` — Multi-stage Spring Boot build: Maven + JDK builder, JRE runtime

**section-4.4** — Minimal Base Images: Distroless, Scratch, and Alpine

- `transfer-distroless-images.sh` — Transfers standard distroless images (base, java21, python3, cc, static, nodejs) from gcr.io to Harbor. Mandatory digest verification and Trivy scan before publication.
- `Dockerfile.distroless-java` — Java application on a distroless runtime image
- `Dockerfile.distroless-python` — Python application on a distroless runtime image

**section-4.5** — Building Without Docker Daemon: Kaniko, BuildKit, and Buildah

- `build-with-kaniko.sh` — GitLab CI Kaniko job template: Harbor authentication, cache support, Harbor-only registry, secret passing.
- `setup-buildah-runner.sh` — Configures GitLab Runner with Buildah: user namespaces, overlay storage, Harbor-only registries.conf.
- `setup-rootless-buildkit.sh` — Configures rootless buildkitd for GitLab runner: user namespaces, overlay storage, Harbor-only registry config, systemd user service.
- `sync-images-skopeo.sh` — Synchronizes base images using Skopeo with digest verification and --all flag for multi-arch manifests. (Shared with §2.4.)
- `verify-harbor-digests.sh` — Daily digest verification for all base images in Harbor against expected digest manifest. Creates manifest if not present.

### Module 5 — Container Security


**section-5.1** — Threat Model and Security Principles

- `audit-containers.sh` — Per-container audit: capabilities, seccomp profile, user (root/non-root), no-new-privileges, sensitive mounts, docker.sock mount.
- `save-environment-snapshot.sh` — Captures security configuration state: SELinux status, key sysctl values, privileged containers, docker group members, daemon.json.
- `security-audit.sh` — Host and Docker daemon security audit: Docker API exposure, privileged containers, sensitive host mounts, SELinux/AppArmor status, docker group membership, daemon.json security parameters.
- `selinux-status-check.sh` — Checks SELinux/AppArmor status on local or multiple hosts. Verifies Docker SELinux integration. Alerts on deviations from Enforcing.

**section-5.2** — Container Hardening

- `check-container-hardening.sh` — Checks running containers for: --privileged flag, dangerous capabilities (SYS_ADMIN, NET_ADMIN, SYS_PTRACE), root user, missing no-new-privileges, unconfined seccomp, sensitive mounts, docker.sock.
- `docker-bench-offline.sh` — Runs Docker Bench for Security from a local Harbor image. Saves CIS benchmark report. Reports PASS/WARN count.
- `lint-dockerfile.sh` — Runs Hadolint with corporate rule file. Creates .hadolint.yaml with standard rules if absent. Fails on ERROR-level violations.

**section-5.3** — Image Signing

- `setup-cosign-vault.sh` — Configures Cosign with a Vault Transit key (ecdsa-p256). Creates signing policy for CI/CD, exports public key, tests signing.
- `sign-image-cosign.sh` — Signs an image via Cosign using Vault Transit key. Logs signing event. Used in CI/CD pipelines.
- `verify-signatures.sh` — Verifies image signature before deployment using Cosign. Exit 1 if no valid signature from authorized key.

**section-5.4** — Vulnerability Scanning in Air-Gapped Environments

- `scan-image.sh` — Scans image with Trivy. Exit 1 on Critical CVEs, exit 2 on High CVEs (configurable). Saves report to file. Offline-capable with pre-loaded DB.
- `setup-trivy-pipeline.sh` — Generates GitLab CI Trivy job template with quality gates, artifact retention, and failure thresholds.
- `update-trivy-db.sh` — Two-mode script: download (internet machine) pulls DB, install (air-gapped) extracts to Trivy cache. Verifies integrity.

### Module 6 — Zero Trust Networking


**section-6.1** — Zero Trust Fundamentals

- `zero-trust-assessment.sh` — Evaluates infrastructure against Zero Trust principles across 5 domains: Identity, Network, Device, Application, Data. Outputs maturity level 1–5 per domain and JSON report.
- `zero-trust-maturity-report.sh` — Generates structured report from assessment results: current state per domain, gaps vs. CISA ZT Maturity Model v2.0, prioritized remediation.

**section-6.2** — Workload Identity: SPIFFE and SPIRE

- `install-spire-offline.sh` — Installs SPIRE Server and Agent from local binaries. Creates systemd units, default server.conf and agent.conf, starts services.
- `register-workload.sh` — Registers a workload in SPIRE with Docker selectors (image, container name). Verifies SVID issuance.
- `verify-svid.sh` — Verifies issued SVID: SPIFFE ID, TTL remaining. PASS if TTL >300s, WARN if <600s, FAIL if expired.

**section-6.3** — mTLS: Mutual Authentication Between Services

- `diagnose-mtls.sh` — Five-step mTLS diagnostics: TLS version/cipher, certificate chain, expiry, CN/SAN match, pg_hba.conf (for PostgreSQL).
- `mtls-coverage-report.sh` — Reports mTLS coverage across all defined services: cert presence, expiry, CN match, client cert enforcement. Warns at <80% coverage.
- `test-mtls-connection.sh` — Tests mTLS between two services: successful connection with cert, rejection without cert, rejection with wrong CA.
- `docker-compose.mtls-example.yml` — Minimal mTLS example: api ↔ PostgreSQL with certificates from Vault PKI
- `pg_hba.conf` — PostgreSQL client authentication: TLS with mandatory client certificate

**section-6.4** — Continuous Verification: Falco and auditd

- `configure-auditd-docker.sh` — Configures auditd rules for Docker infrastructure: binaries, socket, data directories, namespace operations, kernel module operations.
- `falco-alert-handler.sh` — Falco alert handler: reads JSON alerts from stdin, forwards to Alertmanager and Loki with rate limiting.
- `install-falco-offline.sh` — Installs Falco from bundle with kernel module or eBPF probe. Configures JSON output, program output for handler. Starts and enables service.
- `falco-docker-rules.yaml` — Custom Falco rules for Docker in an air-gapped enclave

**section-6.5** — End-to-End Zero Trust: From Connection to Audit Log

- `verify-zero-trust.sh` — Four-level Zero Trust verification: Level 1 (SVID), Level 2 (mTLS), Level 3 (Falco alert generation), Level 4 (auditd Docker events).
- `docker-compose.payment-api.yml` — End-to-end Zero Trust scenario: payment-api + SPIRE + Vault Agent + PostgreSQL
- `falco-payment-rules.yaml` — Falco rules that watch the payment-api → PostgreSQL trust path
- `pg_hba.conf` — PostgreSQL client authentication: TLS with mandatory client certificate
- `pg_ident.conf` — Maps the client certificate CN to a PostgreSQL user
- `postgresql.conf` — PostgreSQL TLS settings for the payment-api scenario

### Module 7 — Network Isolation and Segmentation


**section-7.1** — Docker's Network Model in an Air-Gapped Enclave

- `create-internal-network.sh` — Creates an isolated internal Docker bridge network with verification. Tests absence of default route in the network namespace.
- `inspect-networks.sh` — Inventories all Docker networks: subnets, drivers, internal flag, attached containers. Flags non-internal bridge networks.
- `test-network-isolation.sh` — Verifies network connectivity between containers. Flags ISOLATION_BREACH when containers on different networks can reach each other.

**section-7.2** — DNS in an Air-Gapped Enclave

- `check-dns-config.sh` — DNS diagnostics: resolv.conf nameservers, daemon.json DNS settings, internal host resolution, external DNS blocking, container DNS configuration.
- `install-coredns.sh` — Installs CoreDNS from local archive. Generates Corefile for .internal zone with authoritative records. Creates systemd unit.

**section-7.3** — Traffic Segmentation: Network Isolation and Access Control

- `audit-network-connectivity.sh` — Tests connectivity matrix between all running containers. Reports ISOLATION_BREACH for unexpected cross-container reachability.
- `save-iptables-rules.sh` — Persists current iptables rules to /etc/iptables/rules.v4 and configures restoration via systemd or iptables-services.

**section-7.4** — TLS Inside the Perimeter

- `check-cert-expiry.sh` — Checks validity periods for all certificates in configured directories and live TLS endpoints. Alerts at 30 days (warn) and 7 days (fail).
- `create-internal-ca.sh` — Generates two-level PKI: root CA (4096-bit RSA) and intermediate CA. Installs root CA in system trust store.
- `issue-service-cert.sh` — Issues a service certificate from the internal intermediate CA with specified SANs. Verifies chain.

**section-7.5** — Network Connection Monitoring and Audit

- `network-audit.sh` — Full Docker network configuration audit. Compares against saved baseline, reports new or missing networks.
- `show-container-connections.sh` — Shows active connections for a container via nsenter: network interfaces, routing table, ss output, DNS config.
- `watch-docker-events.sh` — Collects Docker network events in the background, writes to log file and systemd journal.

### Module 8 — Secrets Management with HashiCorp Vault


**section-8.1** — The Secrets Problem and Vault's Architecture

- `audit-secrets-exposure.sh` — Checks for secrets in container environment variables, docker-compose files, image layer history, and .env files.
- `vault-architecture-check.sh` — Checks Vault state: sealed/unsealed, version, active secrets engines, authentication methods, audit logging, Raft cluster configuration.

**section-8.2** — Deploying Vault in an Air-Gapped Enclave

- `init-vault-cluster.sh` — Initializes Vault: generates unseal keys and root token, auto-unseals, enables audit logging, saves to protected file.
- `install-vault-offline.sh` — Installs Vault from local binary: user creation, directories, mlock capability, base vault.hcl with Raft storage and TLS listener.
- `setup-vault-systemd.sh` — Generates systemd unit with correct security parameters (NoNewPrivileges, CapabilityBoundingSet, LimitMEMLOCK=infinity). Starts service.
- `vault-backup.sh` — Creates Vault Raft snapshot with integrity verification. Rotates old backups. Appends to audit log.

**section-8.3** — PKI: Vault as Internal Certificate Authority

- `check-crl-distribution.sh` — Verifies CRL distribution point accessibility for all PKI mounts. Validates CRL format. Tests from client hosts if configured.
- `issue-service-cert-vault.sh` — Issues service certificate from Vault PKI. Saves cert, key, CA chain. Verifies chain.
- `setup-pki-hierarchy.sh` — Two-level PKI in Vault: root CA (87600h), intermediate CA (43800h), base roles for internal services. Configures CRL and issuing URLs.
- `setup-vault-agent-tls.sh` — Configures Vault Agent as a sidecar for automatic container certificate renewal. Creates HCL config and systemd unit.

**section-8.4** — KV Secrets Engine: Static Secrets and Their Organization

- `audit-secret-access.sh` — Analyzes Vault audit log: who accessed which secret and when. Outputs top-20 access patterns.
- `rotate-static-secret.sh` — Rotates a static secret with consumer verification and automatic rollback if consumers fail post-rotation.
- `setup-kv-structure.sh` — Creates KV v2 path structure for a typical enclave: harbor, gitlab, vault, pki, database, spire paths. Creates team access policies.
- `vault-agent-sidecar.sh` — Generates Vault Agent Docker Compose sidecar template for automatic KV v2 secret refresh into shared volume.

**section-8.5** — Dynamic Secrets: Credentials with a Lifetime

- `list-active-leases.sh` — Lists all active leases with expiration times. Warns on leases expiring within configurable threshold.
- `revoke-lease.sh` — Force-revokes a specific lease or all leases under a prefix. Verifies revocation. Logs to audit file.
- `setup-database-engine.sh` — Configures Database engine for PostgreSQL: connection, credential rotation, read-only and read-write roles, test issuance.
- `setup-ssh-engine.sh` — Configures Vault SSH CA: generates signing key, creates operator role, configures target hosts to trust Vault CA.

**section-8.6** — Authentication and Authorization: AppRole, LDAP, and Token Lifecycle

- `generate-root-token.sh` — Emergency root token generation procedure with two-person integrity, unseal key quorum, and immediate revocation reminder.
- `generate-secret-id.sh` — Generates a Secret ID, writes to temp file with tight permissions, logs accessor. Prompts for immediate deletion.
- `setup-approle.sh` — Creates AppRole with constraints: Secret ID TTL, usage count, CIDR restrictions. Outputs Role ID.
- `setup-ldap-auth.sh` — Configures Vault LDAP auth with group-to-policy mapping for all enclave teams.

### Module 9 — CI/CD Pipelines in Isolated Environments


**section-9.1** — GitLab CE: Deployment and Configuration

- `configure-gitlab-airgap.sh` — Disables all external connections: usage ping, Gravatar, Sentry, signup. Configures internal container registry delegation to Harbor.
- `gitlab-backup.sh` — GitLab backup: application archive (gitlab-rake), gitlab-secrets.json, with SHA-256 checksums and rotation.
- `install-gitlab-offline.sh` — Installs GitLab CE from local package. Creates base gitlab.rb with TLS and data directory configuration.
- `register-gitlab-runner.sh` — Registers a Docker runner with Harbor as the only allowed image source, disabled privileged mode, resource limits.

**section-9.2** — Alternative CI/CD Platforms

- `configure-tekton-offline.sh` — Configures Tekton in Kubernetes with Harbor-sourced task images and internal Git for Catalog. Creates base ClusterTask for Docker builds.
- `install-concourse-offline.sh` — Deploys Concourse CI via Docker Compose with Harbor as the only container image source. Generates keys, configures database.
- `install-jenkins-offline.sh` — Installs Jenkins from WAR file with pre-loaded plugins. Disables update site. Creates systemd unit.

**section-9.3** — Pipeline Security

- `audit-pipeline-access.sh` — Analyzes GitLab audit log: CI/CD variable changes, runner configuration changes, permission escalations.
- `configure-runner-security.sh` — Applies GitLab Runner security hardening: permitted image restriction (Harbor only), disabled privileged mode, CPU/memory limits.
- `setup-trivy-pipeline.sh` — Integrates Trivy into GitLab CI with local vulnerability database, quality gates, and artifact retention.

**section-9.4** — Pipeline Integration with Harbor and Vault

- `setup-nexus-mirrors.sh` — Configures Nexus Repository OSS with Maven Central, npm, and PyPI proxy repositories for air-gapped pipeline use.
- `setup-vault-approle-ci.sh` — Configures AppRole in Vault for CI/CD with minimal permissions policy, short token TTL (15min), limited Secret ID uses.
- `sign-image-cosign.sh` — Signs images via Cosign with Vault Transit key in CI/CD pipelines. (Shared with §5.3.)

**section-9.5** — Artifact Management

- `configure-build-cache.sh` — Configures Maven, npm, and pip to use Nexus as the only dependency source: settings.xml, .npmrc, pip.conf, CI variables.
- `install-nexus-offline.sh` — Installs Nexus Repository Manager OSS from local archive. Configures port, data directory, JVM options, systemd unit.
- `setup-harbor-retention.sh` — Configures Harbor image retention policies: keep 30 release tags (v*.*.*), keep 5 feature branch tags. Weekly schedule.

**section-9.6** — Deployment Automation

- `blue-green-deploy.sh` — Blue-green deployment via Nginx upstream switching. Verifies new environment health before switching. Keeps old environment for rollback window.
- `deploy-with-vault.sh` — Deployment with Vault AppRole authentication: fetches secrets, injects via env file, starts container, revokes Vault token immediately.
- `rolling-update.sh` — Sequential service instance update with health check verification and automatic rollback on failure.

### Module 10 — Observability in Air-Gapped Environments


**section-10.1** — The Monitoring Stack

- `deploy-monitoring-stack.sh` — Deploys the full monitoring stack via Docker Compose (Prometheus, Alertmanager, Grafana, Loki) with health check sequencing and configuration from Git repository.
- `transfer-monitoring-images.sh` — Transfers monitoring stack images (Prometheus, Alertmanager, Grafana, Loki, Promtail, exporters) to Harbor with SHA-256 verification, Trivy scan, and version tag enforcement. No :latest tags permitted.

**section-10.2** — Collecting Metrics: Exporters and Instrumentation

- `add-service-target.sh` — Adds a new service target to Prometheus file_sd configuration with hot-reload. Verifies target appears UP.
- `deploy-exporters.sh` — Deploys node_exporter and cAdvisor on infrastructure hosts via SSH. Adds targets to Prometheus file_sd configuration, hot-reloads Prometheus.

**section-10.3** — Alerting Rules and Alertmanager

- `create-silence.sh` — Creates an Alertmanager silence via API. Accepts matcher string, duration, comment. Logs to audit file. Supports dry-run.
- `alerting-rules-base.yml` — Baseline Prometheus alert rules: hosts, disks, containers, Harbor, certificates
- `alertmanager-config.yml` — Alertmanager routing and inhibition with internal webhook receivers only

**section-10.4** — Grafana: Visualization and Dashboards

- `setup-grafana-provisioning.sh` — Configures Grafana provisioning directories: datasources (Prometheus + Loki) and dashboard providers (Infrastructure, Security, Services). Creates baseline dashboard JSON files.
- `dashboards/docker-hosts.json` — Grafana dashboard: Docker host status
- `dashboards/harbor-registry.json` — Grafana dashboard: Harbor storage, operations and health
- `dashboards/vault-status.json` — Grafana dashboard: Vault seal status, leases, API latency

**section-10.5** — Log Aggregation: Loki, Promtail, and Fluent Bit

- `configure-log-retention.sh` — Configures Loki Compactor retention policies. Configures Docker log rotation in daemon.json (max-size, max-file). Verifies compliance with FISMA 1-year requirement.
- `deploy-loki-promtail.sh` — Deploys Loki and Promtail via Docker Compose. Deploys Promtail to infrastructure hosts via SSH. Collects Docker container logs, syslog, and Vault audit logs.
- `logql-examples.md` — Practical LogQL queries for Grafana Explore and log-based alerts

### Module 11 — Day-2 Operations


**section-11.1** — Backup

- `backup-all.sh` — Unified backup for all components: PostgreSQL, Harbor blobs, Vault Raft snapshot, GitLab application + secrets, configuration files. Generates SHA256SUMS, rotates old backups, updates Prometheus metric.
- `restore-postgres.sh` — PostgreSQL restore from gzipped dump with pre/post row count verification. Supports single database or full pg_dumpall restore.
- `test-backup-restore.sh` — Backup verification procedure: starts isolated test environment, restores from backup, runs functional checks, measures restore time. Records in test history log.

**section-11.2** — Update Procedures in an Air-Gapped Enclave

- `gitlab-upgrade-path.sh` — GitLab upgrade path verification: checks for major version jumps, verifies pre-upgrade backup, checks package bundle availability, generates rollback plan.
- `update-docker-rolling.sh` — Sequential Docker Engine update across multiple hosts. (Shared with §2.5.)
- `update-system-packages.sh` — OS package update from internal Nexus mirror. Verifies no external repository URLs. Logs to audit file. Supports dry-run.

**section-11.3** — Capacity Planning

- `capacity-report.sh` — Comprehensive resource utilization report: disk usage from Prometheus and local df, Harbor storage, projection toward exhaustion.
- `harbor-gc.sh` — Harbor garbage collection via API: pre-GC measurement, trigger, progress monitoring, post-GC measurement, reclaimed space report.
- `capacity-dashboard.json` — Grafana capacity planning dashboard with `predict_linear` forecasts

**section-11.4** — Incident Response

- `incident-report-template.md` — Post-incident review template
- `runbooks/disk-full.md` — Runbook: disk full
- `runbooks/harbor-unavailable.md` — Runbook: Harbor unavailable
- `runbooks/vault-sealed.md` — Runbook: Vault sealed

**section-11.5** — Disaster Recovery

- `dr-test.sh` — DR test framework: validates backup age and completeness (RPO check), runs restore procedure, measures RTO, generates test report. Records in DR test history.
- `full-restore-procedure.sh` — Full infrastructure restoration sequence: DNS → Vault unseal → Harbor → databases → application services → GitLab. Per-step health checks, timing, RTO measurement.
- `dr-plan-template.md` — Disaster recovery plan template (Contingency Plan annex, CP-2)

**section-11.6** — Daily Operations

- `check-cert-expiry.sh` — Certificate expiry checker: scans configured directories and live TLS endpoints. 30-day warning, 7-day failure threshold.
- `harbor-maintenance.sh` — Biweekly Harbor maintenance: images with stale scan results, images with 0 pulls in 90+ days, GC status, storage summary.
- `morning-check.sh` — Infrastructure morning status report: active alerts, host availability, container health, disk utilization, backup age, service reachability.
- `checklists/gitlab-upgrade.md` — Checklist: GitLab upgrade
- `checklists/harbor-upgrade.md` — Checklist: Harbor upgrade
- `checklists/rotate-keys.md` — Checklist: key and secret rotation
- `checklists/transfer-new-image.md` — Checklist: transferring a new image into the enclave

### Module 12 — Compliance and Authorization: US Federal, DoD, and EU Frameworks


**section-12.1** — US Federal: FISMA, NIST, and FedRAMP

- `check-trivy-db-age.sh` — Checks Trivy DB freshness from metadata.json or file mtime. Exports age as Prometheus metric via pushgateway or textfile. Alerts at 30 days, hard failure at 60 days.
- `conmon-report.sh` — Monthly ConMon report for FISMA/FedRAMP POA&M maintenance: vulnerability scans, backup status, patch status, access review, certificate expiry. Outputs RED/YELLOW/GREEN status.
- `ssp-component-inventory.sh` — Generates current component inventory for SSP CM-8 maintenance: running containers, versions, network interfaces, Harbor registry contents. Outputs text and JSON.

**section-12.2** — DoD and Defense Contractors: CMMC, STIG, and RMF

- `cmmc-evidence-check.sh` — Verifies evidence artifacts exist and are current for each CMMC Level 2 domain (AC, AU, CM, IA, IR, MA, MP, RA, SC, SI). Reports gaps and stale artifacts.
- `inventory-base-images.sh` — Generates base image provenance report: source, transfer date, digest, scan status. (Shared with §4.1.)
- `stig-check-docker.sh` — Automated DISA STIG check: CAT I (TCP socket, privileged containers, docker.sock mount), CAT II (seccomp, SELinux, audit rules, live-restore, content trust), CAT III (logging, userns). Exit codes by severity.

**section-12.3** — Critical Infrastructure: ICS/OT Context

- `check-kev-exposure.sh` — Compares installed host packages against CISA KEV catalog. Downloads catalog if stale. Reports affected components with KEV dates and remediation deadlines per BOD 22-01.
- `check-trivy-db-age.sh` — (See §12.1 — same script referenced in both sections.)
- `verify-network-isolation.sh` — Tests network isolation between defined zones by attempting connections across zone boundaries. Reads zone definition file. Reports ISOLATION_BREACH findings.

**section-12.4** — EU Frameworks: NIS2, Common Criteria, and National Guidelines

- `compliance-matrix.sh` — Generates cross-framework compliance mapping: C-block controls → NIST SP 800-53, NIST SP 800-171, CMMC Level 2, NIS2 Article 21, ENISA. Outputs text, CSV, or JSON.
- `sbom-generate.sh` — Generates CycloneDX or SPDX SBOM for a container image using Syft. Integrates into GitLab CI post-build. Computes SHA-256 for audit chain.
- `tls-audit.sh` — Enumerates all service endpoints (Harbor, Vault, GitLab, Prometheus, Grafana, Loki, Alertmanager, SPIRE), tests TLS version and cipher suite, reports non-compliant configurations per NIST SP 800-52r2.

### Appendices

- `appendix/appendix-a/generate-control-map.sh` — Generates a NIST SP 800-53 control-to-script map
- `appendix/appendix-b/full-stig-assessment.sh` — Runs a consolidated DISA STIG / Container Platform SRG assessment using the section scripts
- `appendix/appendix-c/list-scripts.sh` — Builds the script catalog from this repository and checks shebang, strict mode and execute bits

---

## License

MIT — see [LICENSE](LICENSE).
