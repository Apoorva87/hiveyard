# Local Buzz relay

Use Apple Container 1.3.1 on an Apple Silicon Mac, Bash, jq, OpenSSL, and curl. Hiveyard follows the production bundle from the Buzz repository. The relay uses PostgreSQL 17, Redis 7 with an append-only file, Silo (S3-compatible object storage), and its own git directory. The launcher runs the upstream bucket setup client and enables embedded migrations on startup. [Upstream bundle](https://github.com/block/buzz/tree/630922a9e1f891380a61f5b7d726d05ca948cc64/deploy/compose)

## First launch

Run the commands in this section from `infra/apple-container/relay/`. Start with the owner's identity. A fresh self-hosted Buzz installation discovers the online community before it offers a private-key import, so generate the owner key before launching the relay.

**Fresh owner.** Run `./relay.sh init-new`. This fetches the pinned macOS ARM64 NAK utility, verifies its SHA-256, then runs its local key-generation and derivation commands. It initializes the closed relay with the public key and saves the matching private import file as `owner-key.txt` (mode 0600) in the private operator directory. To initialize fully offline, point `HIVEYARD_NAK` at a predownloaded executable copy of the same release asset. The command checks the same digest for both paths. [NAK release](https://github.com/fiatjaf/nak/releases/tag/v0.22.3)

**Existing owner.** Run `./relay.sh init 'your-64-character-lowercase-hex-public-key'` instead. A signed-in Buzz owner can copy this value from **Buzz → Identity**. Keep the matching private key in the owner's custody.

Both init commands preserve existing relay configuration. `HIVEYARD_RELAY_STATE` selects an alternative private directory outside the checkout. Preserve the operator files and the owner's private key across restarts. Keep the private key out of agent workspaces, containers and transcripts.

The launcher checks the HTTPS readiness endpoint using Apple's URLSession client in the owner's macOS login. It requires HTTP 200 for the configured hostname and disables redirects. If the issuer is untrusted, it verifies the same endpoint with the exported CA and checks the login keychain before offering to install the hostname-specific trust. A connection error or an inaccessible keychain stops that step. Retry from Terminal.app with the owner's login keychain available.

For manual setup, start the services and inspect the CA fingerprint. If this CA needs trust, install it for the configured relay hostname. Replace `localhost` in the trust command when using a custom hostname.

```sh
container system start
./relay.sh up

relay_state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-"$HOME/.local/state"}/hiveyard/relay}
openssl x509 -in "$relay_state/root.crt" -noout -fingerprint -sha256
security add-trusted-cert -r trustRoot -p ssl -s localhost \
  -k "$HOME/Library/Keychains/login.keychain-db" "$relay_state/root.crt"
```

On first launch of Buzz, choose **Other options**, enter the relay's HTTPS origin, select **Continue**, then **Use an existing key** if prompted. On **Enter your private key**, choose **Browse** and select the private `owner-key.txt`. Use **⌘⇧G** in the picker to navigate to the private operator directory. Confirm the public identity preview and complete the community join. Preserve the owner's key in a protected backup. [Buzz first-run choice](https://github.com/block/buzz-app/blob/v1.0.6/src/features/identity/ConnectChoice.tsx) · [Key import](https://github.com/block/buzz-app/blob/v1.0.6/src/features/identity/KeyImport.tsx)

The default community is **https://localhost:8443**. The launcher enables relay membership checks and authenticated requests. The human and each Buzz-managed agent keep their own identities. Use Buzz's native membership and agent setup to admit them. The desktop Join field accepts secure origins. [Desktop origin parser](https://github.com/block/buzz-app/blob/v1.0.6/src/features/communities/destination.ts)

## Endpoints and operations

| Client | Endpoint |
| --- | --- |
| Mac | `https://localhost:8443` or `wss://localhost:8443`, published on IPv4 loopback |
| Container probe | Caddy's current IP on port 8443 with the same TLS hostname and CA |
| Relay → PostgreSQL, Redis, Silo | Current inspected container IPv4 addresses on ports 5432, 6379, and 9000 |
| Caddy → relay | Relay container IP on port 3000 |
| Relay's own readiness | `http://127.0.0.1:8080/_readiness` inside the relay |

```sh
./relay.sh status
./relay.sh check
./relay.sh logs relay
./relay.sh down
./relay.sh up
```

`check` requests TLS readiness both from the Mac and from a disposable unprivileged Linux client on the host-only `hiveyard-buzz` network. The client mounts only the exported public CA certificate. It supplies curl's hostname mapping explicitly because a worker's own loopback belongs to the worker. For a long-lived worker, choose a shared DNS hostname with `HIVEYARD_RELAY_HOST` **at init**, configure host and worker DNS for that name, trust it in both runtimes, and use that name in the macOS trust command. For host-only trials, `localhost` works without DNS changes. [Apple Container networking](https://github.com/apple/container/blob/1.3.1/docs/networking.md)

`down` stops only the five Hiveyard relay containers. It retains six named volumes (Postgres, Redis, object storage, git, Caddy data, Caddy config), including the TLS authority. On the next `up`, the launcher recreates stopped container definitions, re-reads peer addresses, and reuses the volumes. Capture any needed service logs before the next `up`. If an individual dependency restarts with a new address, run `down` and then `up` to refresh the dependent containers. To check persistence, record a signed message event ID in the private community, cycle the stack, then open the same event in Buzz and compare its contents.

The private `relay.env` contains stable relay signing and git-hook keys, database/Redis passwords, and S3 credentials. Keep its backup with the protected data. A recoverable relay backup covers the Postgres database, Redis persistence, the full Silo bucket, git data, Caddy volumes and private operator configuration together. Container inspection and logs may contain credentials or private data. Keep raw output in the operator's private storage. [Upstream backup checklist](https://github.com/block/buzz/blob/630922a9e1f891380a61f5b7d726d05ca948cc64/deploy/compose/run.sh)

## Stop the team or retire the installation

Finish or interrupt active work in Buzz first. From the repository root, run `./stop.command` to stop the seven Hiveyard Linux services. Use `checks/status.sh` to see their state, networks, published ports and the managed harness versions. A normal stop retains the named volumes, networks, login-keychain certificate trust, owner key and grants. Buzz owns its native agents. Quit Buzz from its app menu if desired.

**Permanent teardown.** Use these steps only to retire this team after verifying the backups and owner-key recovery. Deleting a volume permanently removes its database, object store, trace history or private CA. If other projects use an object or certificate, retain it. Run the status check and identify the team’s stopped containers; execute only the commands for resources that exist and belong to this installation.

1. Stop the services with `./stop.command`. Remove the stopped definitions before removing their storage.

   ```sh
   container delete hiveyard-buzz-tls hiveyard-buzz-relay hiveyard-buzz-silo hiveyard-buzz-redis hiveyard-buzz-pg
   container delete hiveyard-gbrain
   container delete hiveyard-jaeger
   ```

2. Delete the named volumes and isolated networks that you verified for retirement.

   ```sh
   container volume delete hiveyard-buzz-pg hiveyard-buzz-redis hiveyard-buzz-silo hiveyard-buzz-git hiveyard-buzz-tls-data hiveyard-buzz-tls-config
   container volume delete hiveyard-gbrain
   container volume delete hiveyard-jaeger-badger
   container network delete hiveyard-buzz
   container network delete hiveyard-traces
   ```

3. Remove this relay's trust and certificate from the owner’s login keychain. Compare the SHA-256 fingerprint displayed by Keychain Access with the saved public CA before executing the removal.

   ```sh
   relay_state=${HIVEYARD_RELAY_STATE:-${XDG_STATE_HOME:-"$HOME/.local/state"}/hiveyard/relay}
   openssl x509 -in "$relay_state/root.crt" -noout -fingerprint -sha256
   ```

   After confirming the fingerprint, substitute its 64 hex digits (without colons) below.

   ```sh
   security delete-certificate -t -Z YOUR_VERIFIED_SHA256 "$HOME/Library/Keychains/login.keychain-db"
   ```

4. The private operator directory contains `relay.env`, `root.crt` and, for a generated owner, `owner-key.txt`. Review their backups before choosing which files to delete. Keep the owner key if any other community uses that identity. Review GBrain grants and backups in `${HIVEYARD_PRIVATE_DIR:-$HOME/.hiveyard}` separately. Buzz's app profile, runtime sign-in state and shared OCI image cache each have their own lifecycle.

## Why this image matches the desktop source

Desktop v1.0.6 builds its bundled CLI from commit `630922a9e1f891380a61f5b7d726d05ca948cc64`. The registry returned `MANIFEST_UNKNOWN` for that commit's image tag. Its direct parent `8f3f4e266a25d8112d687cfbc1d41feeeebcaf59` has a published ARM64 relay image whose OCI revision label matches the full parent hash. The intervening commit changed the CLI, test configuration, and documentation. Relay implementation, dependency lock, image recipe, and deployment files are identical. `images.lock` records the immutable ARM64 manifests for that image and its dependencies. The live Buzz handoff is the remaining compatibility test. [Desktop CLI build](https://github.com/block/buzz-app/blob/v1.0.6/scripts/build-buzz-cli.mjs) · [Upstream diff](https://github.com/block/buzz/commit/630922a9e1f891380a61f5b7d726d05ca948cc64)

To reproduce a source build at the bundled CLI revision, run the following commands in a fresh source checkout. The normal launcher uses the locked published image.

```sh
git clone https://github.com/block/buzz.git buzz-source
git -C buzz-source checkout --detach 630922a9e1f891380a61f5b7d726d05ca948cc64
container build --platform linux/arm64 --target runtime \
  --build-arg BUZZ_SOURCE_SHA=630922a9e1f891380a61f5b7d726d05ca948cc64 \
  -t hiveyard-buzz:630922a9 buzz-source
```
