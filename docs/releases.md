# Geared releases

Choose a version from [GitHub Releases](https://github.com/geared-team/geared/releases). The [container registry](https://github.com/geared-team/geared/pkgs/container/geared/versions) lists image tags without the initial `v`. For example, release `v0.2.0` uses `ghcr.io/geared-team/geared:0.2.0`. Use the digest in the release bundle for deployments. Skip technical tags that start with `stage-` or `sha256-`.

In Community v0.2.0 or later, open **Settings > Instance > Updates**. Select **Check for updates** to contact GitHub. The overview shows a newer release and its changelog until the server restarts or you check again. Set `GEARED_AVAILABLE_VERSION` to compare with an approved version offline.

## Try a public release locally

Use Docker Compose v2.23 or later. Choose a location for the new `geared` directory. These commands require a public release and image.

```sh
mkdir geared && cd geared
curl -fsSLO https://geared.team/compose.yaml
docker compose up -d --wait
docker compose exec geared bin/setup
```

Open the private link within 15 minutes. Create the first administrator account. Open Setup to connect a laptop.

The file includes PostgreSQL and pins the application image by digest. The server listens on localhost. Run `docker compose down` to stop it and keep the data.

## Verify and install a specific version

Use a Linux AMD64 or ARM64 host with Docker Engine and Docker Compose v2.23 or later. Install Bash, curl, GNU sha256sum and Cosign 3. Start in an empty directory.

Get the release tag from a trusted source. Set `TAG` to the exact tag, including the initial `v`. Run these commands in Bash.

```bash
set -euo pipefail
repo=geared-team/geared
base="https://github.com/$repo/releases/download/${TAG:?Set TAG}"
identity="https://github.com/$repo/.github/workflows/image.yml@refs/tags/$TAG"
verify=(--certificate-identity "$identity" --certificate-oidc-issuer https://token.actions.githubusercontent.com)
for file in RELEASE-SHA256SUMS release.sigstore.json SHA256SUMS {amd64,arm64,hex}.cdx.json {amd64,arm64}.NOTICES.txt \
  compose.yaml postgres-tls.sh client.json CHANGELOG.md releases.md; do
  curl -fsSL "$base/$file" -o "$file"
done
cosign verify-blob "${verify[@]}" --bundle release.sigstore.json RELEASE-SHA256SUMS
sha256sum -c RELEASE-SHA256SUMS
sha256sum -c SHA256SUMS
image=$(sed -n 's/^    image: \(ghcr\.io\/geared-team\/geared@sha256:.*\)$/\1/p' compose.yaml | sort -u)
test "${image%@*}" = ghcr.io/geared-team/geared
[[ ${image##*@} =~ ^sha256:[a-f0-9]{64}$ ]]
cosign verify "${verify[@]}" "$image"
cat CHANGELOG.md
```

Stop if any check fails. Compare the image digest in `compose.yaml` with the release notes. Check the CLI version in `client.json`. Keep the verified files for installation.

```bash
docker compose -p geared -f compose.yaml up -d --wait
curl -fsS http://127.0.0.1:4000/readyz
docker compose -p geared -f compose.yaml exec geared bin/setup
```

Open the private setup link on the host. Create the administrator account. Make a token in Setup. Use the installer from this server. Send a test event and check its receipt in Setup.

The release file includes `postgres-tls.sh`. The database uses the script at startup and for certificate renewal. The default listener accepts local connections only. For HTTPS, point your hostname to the server. Open TCP ports 80 and 443. Prefix each `docker compose up` command with `HOST=geared.company.com`, including upgrades. Replace the example hostname. Keep the application and database ports private.

## Upgrade

See the [published upgrade and recovery results](published-upgrade.md) for v0.1.0 and v0.2.0.

Each pull request tests an upgrade from the latest published Community release. CI checks the administrator account, saved events, application key and active and revoked tokens. It also restores the previous version from a snapshot. Add a new migration for each schema change. CI rejects changes to published Community migrations.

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

## Database baseline

A full installation on an empty database loads the v0.2.0 schema in one Ecto migration transaction. Community uses `priv/repo/baseline.sql`. Cloud uses `cloud/priv/repo/baseline.sql`. Ecto then runs later migrations. Existing databases, tenant schemas and partial migrations use the original migration files. Keep the published migrations for upgrades and rollback.

Use `mix ecto.migrate` or the release migration command. Do not load the SQL files directly. Ecto creates the version table and records the last baseline version. Cloud also publishes the shared versions for new organizations.

Add new migrations after the baseline. Keep the baseline fixed until the next consolidation. CI compares the resulting schemas, permissions, initial rows and migration versions with a full replay.

Run the comparison with PostgreSQL 17 and its command line tools. The script creates and removes two temporary test databases per edition.

```sh
MIX_ENV=test GEARED_EDITION=community mix run --no-start scripts/test/structure.exs
MIX_ENV=test GEARED_EDITION=cloud mix run --no-start scripts/test/structure.exs
```

To rebuild a baseline, append `--write` to the corresponding command. Run the comparison again before committing.

## Release checks for maintainers

The official Community image is `ghcr.io/geared-team/geared`. Follow the [package setup and verification instructions](supply-chain.md) before the first release.

- Protect `main` and the `v*` tags. Require the pull request checks `test (community)`, `test (cloud)`, `checkout`, `gitleaks` and `scan` on main. Block force pushes and branch deletion. Restrict tag creation to release maintainers. Prevent tag changes and deletion.
- Require review for the `production` and `release` environments. Restrict production to `main` and release to version tags. Store the app-specific `FLY_API_TOKEN` only in production. Limit package writes to the release workflow. It uses the temporary GitHub token.
- Review the compatible CLI build and its four binaries. Record its full version and the SHA-256 of `latest.json` in `.github/client.json`. A null checksum blocks deployment and release. The downloader selects the exact CLI tag and checks all four files.
- Private deployments require a normal push, a verified signature on the current main commit and successful CI checks. These checks run inside the workflow. Anyone who can change the workflow can remove them. Set `FLY_DEPLOY_ENABLED=false` to stop automatic deployments. Public deployments require a protected main branch and `FLY_DEPLOY_ENABLED=true`. Set `RELEASE_ENABLED=true` only after you configure the public release environment. Private repositories cannot publish a server release through this workflow.
- Add a changelog heading such as `## v1.2.3`. Include the CLI build, migration impact and recovery requirements. Match the application version in `mix.exs`. Release only a reviewed commit from main.
- Public CI tests a clean source build without a client and runs the restore script on a disposable Linux runner. The main workflow requires CI and vulnerability scans before a Fly deployment.
- Create a new version tag on a commit with a signature that GitHub has verified. The release job checks the tag again before publication. If the upload fails after the image tag exists, rerun the failed job with the same image digests. The job rejects a different digest for an existing version.
- Both native release runners test a fresh installation, a synthetic event, token revocation, restart and recovery. After the first release, each runner also upgrades the previous public bundle and restores its stopped volumes.
- Both runners also test an isolated installation. They configure the CLI for Claude Code and Codex and queue four synthetic events offline. They check that each event arrives once after reconnection. They verify that the administrator can export both sessions.
- Each runner pushes a staging tag after its checks pass. The final job combines the two digests and checks the Linux platforms. It publishes the numeric version and attaches the bundle to GitHub. It leaves `latest` unchanged.
- After publication, wait for both `public` jobs before you announce the release. Each job downloads the GitHub assets and pulls the native GHCR image without release credentials.
- The jobs check the signatures, both Linux architectures, the numeric image tag and the CLI manifest. They compare all asset checksums with the signed list from the publish job.
- Each job installs the public bundle and tests the native CLI, ingestion, restart and recovery. From the second release, it also verifies the previous bundle, upgrades it and restores its backup.
- A failed public check leaves the release online. For a temporary download failure, rerun only the failed jobs. For a defective release, warn operators and publish a corrected version with a new tag.
