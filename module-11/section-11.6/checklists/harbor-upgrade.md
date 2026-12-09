# Checklist: Harbor Upgrade

**Version:** __________ → __________  
**Date:**    __________  
**Engineer:** __________  
**Change ticket:** __________  

---

## Preparation

- [ ] Review the new version's release notes for database schema changes and supported upgrade paths
- [ ] Download the new Harbor **offline installer** and transfer it into the enclave through the inspection zone (verify SHA-256)
- [ ] Confirm the installer images passed Trivy scanning
- [ ] Test the upgrade in the test environment

## Before the Upgrade

- [ ] Back up the database: `docker exec harbor-db pg_dump -U postgres registry > harbor-db-$(date +%Y%m%d).sql`
- [ ] Back up blob storage: `tar czf harbor-data-$(date +%Y%m%d).tar.gz /data/harbor/registry`
- [ ] Back up the configuration: `cp harbor.yml harbor.yml.$(date +%Y%m%d)` and the certificate directory
- [ ] Record the current version: `docker exec harbor-core cat /harbor/VERSION`
- [ ] More than 20 GB free on the storage volume

## Upgrade

- [ ] Stop Harbor: `cd /opt/harbor && docker compose down`
- [ ] Move the old installation aside: `mv /opt/harbor /opt/harbor-<old-version>` and unpack the new installer into `/opt/harbor`
- [ ] Load the new images: `docker load -i harbor.<version>.tar.gz`
- [ ] Migrate the configuration: `docker run -it --rm -v /:/hostfs goharbor/prepare:<new-version> migrate -i /opt/harbor/harbor.yml` (using the copied `harbor.yml`)
- [ ] Install: `./install.sh` (add `--with-trivy` and other options exactly as in the original installation)
- [ ] Watch the automatic database migration: `docker logs -f harbor-core`

## Verification

- [ ] `curl -sf https://harbor.internal.company.local/api/v2.0/health` — all components healthy
- [ ] `docker pull harbor.internal.company.local/library/alpine:3.19` — succeeds
- [ ] Log in to the Harbor UI and check the image list
- [ ] Confirm vulnerability scanning works
- [ ] Confirm replication rules and robot accounts still work

## Close-Out

- [ ] Update the Harbor version in the system component inventory (CM-8)
- [ ] Commit the new `harbor.yml` to the configuration repository
