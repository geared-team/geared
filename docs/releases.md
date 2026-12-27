# Geared releases

## Install a published version

These instructions require a public release, Linux, Docker Engine and Docker Compose with support for `!reset`. Use an empty directory. Set `TAG` to the exact release tag from GitHub, including the initial `v`.

```bash
set -eu
base="https://github.com/geared-team/geared/releases/download/${TAG:?Set TAG}"
for file in compose.yaml compose.caddy.yaml Caddyfile postgres-tls.sh client.json CHANGELOG.md releases.md SHA256SUMS; do
  curl -fsSL "$base/$file" -o "$file"
done
sha256sum -c SHA256SUMS
cat CHANGELOG.md
```

Stop if any check fails. Compare the image digest in `compose.yaml` with the release notes. Check the CLI version in `client.json`. The checksums detect damaged files. They cannot authenticate a compromised release.

```bash
docker compose -p geared -f compose.yaml up -d --wait
curl -fsS http://127.0.0.1:4000/readyz
docker compose -p geared -f compose.yaml exec geared bin/geared-server setup
```

Open the private setup link on the host. Create the administrator account. Make a token in Setup. Use the installer from this server. Send a test event and check its receipt in Setup.

Keep `postgres-tls.sh` beside `compose.yaml`. The database uses the script at startup and for certificate renewal. The default listener accepts local connections only. For HTTPS, configure DNS and set `PHX_HOST` in a private `.env` file. Add `-f compose.caddy.yaml` after `-f compose.yaml` in every Compose command. Keep the application and database ports private.

## Upgrade

1. Download the next bundle into a separate directory. Verify it as above. Read its migration notes.
2. Record the current project name, image digest and CLI version. Keep the old bundle and private settings.
3. Pause ingestion. Run `docker compose -p geared -f compose.yaml down` in the old directory. Never add `-v` here.
4. Take a cold snapshot of the stopped volumes. Include `geared_db`, `geared_db_password`, `geared_data` and any Caddy volumes. Save external secrets with the snapshot. Protect the backup from other users.
5. Test the restore on an isolated host. Check access and historical totals before the upgrade.
6. Copy the private settings into the new directory. Use the original project name and the same Compose options.
7. Run `docker compose -p geared -f compose.yaml up -d --wait` in the new directory. Startup applies migrations.
8. Run `docker compose -p geared -f compose.yaml exec geared bin/geared-server doctor`. Check readiness, historical totals and a test event. Resume ingestion after these checks pass.

## Roll back

Stop ingestion and the new stack. Preserve its volumes separately for recovery. Restore the entire pre-upgrade snapshot into empty volumes with the original names and ownership. Restore the matching secrets and private settings. Start the old bundle with the same project name and options. Repeat the upgrade checks before you resume ingestion. Restore the previous CLI from that server if necessary.

An older image can fail against a newer schema. A snapshot restore loses writes after the snapshot. Reconcile later events before you discard the failed installation.

## Release checks for maintainers

Create the Docker Hub organization and its Geared repository before you enable publication. Set the GitHub variable `DOCKERHUB_NAMESPACE` to the organization name. Set `DOCKERHUB_USERNAME` to the account that owns the publishing token. See [release verification](supply-chain.md).

- Protect `main` and the `v*` tags. Require the pull request checks `test` and `checkout` on main. Block force pushes and branch deletion. Restrict tag creation to release maintainers. Prevent tag changes and deletion.
- Require review for the `production` and `release` environments. Restrict production to `main` and release to version tags. Store the app-specific `FLY_API_TOKEN` only in production. Store the repository-specific `DOCKERHUB_TOKEN` only in release. Make numeric version tags immutable on Docker Hub.
- Review the compatible CLI build and its four binaries. Record its full version and the SHA-256 of `latest.json` in `.github/client.json`. A null checksum blocks deployment and release. The downloader selects the exact CLI tag and checks all four files.
- Private deployments require a normal push, a verified signature on the current main commit and successful CI checks. These checks run inside the workflow. Anyone who can change the workflow can remove them. Set `FLY_DEPLOY_ENABLED=false` to stop automatic deployments. Public deployments require a protected main branch and `FLY_DEPLOY_ENABLED=true`. Set `RELEASE_ENABLED=true` only after you configure the public release environment. Private repositories cannot publish a server release through this workflow.
- Add a changelog heading such as `## v1.2.3`. Include the CLI build, migration impact and recovery requirements. Match the application version in `mix.exs`. Release only a reviewed commit from main.
- Public CI tests a clean source build without a client and runs the restore script on a disposable Linux runner. The main workflow requires CI and vulnerability scans before a Fly deployment.
- Both native release runners test a fresh installation, a synthetic event, token revocation, restart and recovery. After the first release, each runner also upgrades the previous public bundle and restores its stopped volumes.
- Each runner pushes a staging tag after its checks pass. The final job combines the two digests and checks the Linux platforms. It publishes the numeric version and attaches the bundle to GitHub. It leaves `latest` unchanged.
- After publication, repeat the installation from the public URL on a clean host. Verify the release digest, the CLI version and a test event.
