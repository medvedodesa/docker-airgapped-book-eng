# Checklist: Transferring a New Image into the Enclave

**Image:**        __________  
**Requested by:** __________  
**Date:**         __________  
**Engineer:**     __________  

---

## On the Internet-Connected Machine (Zone 0)

- [ ] Confirm the image is official (Docker Official Image, Verified Publisher, or Iron Bank where required)
- [ ] Confirm the image's Dockerfile is publicly available (open source)
- [ ] Pull the image: `docker pull <image>:<tag>`
- [ ] Record the digest: `docker inspect --format='{{index .RepoDigests 0}}' <image>:<tag>`
- [ ] Run a Trivy scan: `trivy image --severity HIGH,CRITICAL <image>:<tag>`
- [ ] Confirm there are no CRITICAL vulnerabilities (or document approved exceptions)
- [ ] Save the image: `docker save <image>:<tag> -o <image-tag>.tar`
- [ ] Record the archive checksum: `sha256sum <image-tag>.tar > <image-tag>.tar.sha256`
- [ ] Save the Trivy result: `trivy image --format json <image>:<tag> > trivy-<image-tag>.json`

## Transfer Through the Inspection Zone

- [ ] Scan the media with anti-malware at the inspection station
- [ ] Verify the checksum after transfer: `sha256sum -c <image-tag>.tar.sha256`
- [ ] Record the transfer in the transfer log

## Inside the Enclave

- [ ] Load the image: `docker load -i <image-tag>.tar`
- [ ] Retag for Harbor: `docker tag <image>:<tag> harbor.internal.company.local/<project>/<image>:<tag>`
- [ ] Push to Harbor: `docker push harbor.internal.company.local/<project>/<image>:<tag>`
- [ ] Confirm the image appears in the Harbor UI
- [ ] Confirm Harbor rescanned the image
- [ ] Notify the requester that the image is available

## Documentation

- [ ] Add it to the base image register: source, date, digest, Trivy result
- [ ] Commit `trivy-<image-tag>.json` to the documentation repository
