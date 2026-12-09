# Checklist: Key and Secret Rotation

**Rotation type:** _________  (AppRole / PKI CA / KV secrets / all)  
**Scheduled date:** __________  
**Engineer:**       __________  

---

## KV Secret Rotation (passwords, tokens)

- [ ] Identify the secrets due for rotation (from the rotation matrix)
- [ ] Generate a new value for each secret
- [ ] Write it to Vault: `bash rotate-static-secret.sh secret/prod/<service>/<key>`
- [ ] Confirm the new version is current: `vault kv get secret/prod/<service>/<key>`
- [ ] Restart consuming services (or wait for Vault Agent to re-render)
- [ ] Verify services work after rotation
- [ ] Update the secret's metadata with the rotation date

## AppRole Secret ID Rotation

- [ ] For each AppRole: `bash generate-secret-id.sh <role_name>`
- [ ] Confirm the Secret ID was delivered to the service through CI/CD
- [ ] Confirm the service authenticates successfully with the new Secret ID

## PKI Certificate Reissue (scheduled)

- [ ] Check that Vault Agent is running: `systemctl status vault-agent`
- [ ] Trigger renewal manually if needed: restart Vault Agent
- [ ] Confirm the service picked up the new certificate: `bash check-cert-expiry.sh`

## Intermediate CA Rotation (annually)

- [ ] Generate a new intermediate CA: `vault write pki_int/intermediate/generate/internal ...`
- [ ] Sign it with the root CA (offline root ceremony): `vault write pki/root/sign-intermediate ...`
- [ ] Import the signed certificate: `vault write pki_int/intermediate/set-signed ...`
- [ ] Wait for all service certificates to be reissued automatically
- [ ] Check the CRL distribution point: `bash check-crl-distribution.sh`

## Close-Out

- [ ] Record the rotation in the log: date, who performed it, what was rotated
- [ ] Update the rotation matrix with the next scheduled rotation date
