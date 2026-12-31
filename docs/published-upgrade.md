# Published Community upgrades

## Check the latest release against a candidate

The [platform workflow](../.github/workflows/platform.yml) runs [the upgrade test](../scripts/test/published-upgrade.sh) on AMD64 and ARM64 before it stages the image. It uses the latest stable release that precedes the candidate. The existing smoke test also checks token revocation and recovery from stopped volumes.

To repeat the upgrade test, use a disposable Docker host with Docker Compose, Buildx, Cosign, curl, jq and sha256sum. Start in the repository root. Use new directories for both bundles. Replace `v0.2.0` with the latest stable tag for future releases.

```sh
scripts/download-release v0.2.0 previous
docker build --build-arg GEARED_EDITION=community -t geared:local .
scripts/ci-assets current geared:local
docker pull postgres:17
scripts/test/published-upgrade.sh previous current
```

The test creates an internal network and publishes no ports. It starts the candidate on the original volumes and compares the data before the first new write. It removes the test project and its volumes on exit.

## Local upgrade on 31 December 2026

The Linux ARM64 test upgraded [v0.2.0](https://github.com/geared-team/geared/releases/tag/v0.2.0) to a Community build from the working tree at `ebe63d40` with local changes. Both servers reported version 0.2.0. The number of applied migrations increased from 78 to 79.

- All four event rows matched as JSON. All session IDs, the application key checksum and the administrator session token hash matched.
- The candidate accepted the original administrator session token and confirmed administrator privileges. The original ingestion token added a fifth event and a fifth session.

The test used the cached v0.2.0 image at the digest below and local image ID `ea41a71f1ee8`. The published Compose file matched the SHA-256 checksum from GitHub. This run omitted Cosign verification, the bundled client, browser cookies and backup recovery.

## Published upgrade and recovery on 29 December 2026

The upgrade from [v0.1.0](https://github.com/geared-team/geared/releases/tag/v0.1.0) to [v0.2.0](https://github.com/geared-team/geared/releases/tag/v0.2.0) kept all four events and the administrator session. Both recovery tests restored v0.1.0. The older command-line client (CLI) sent new events to all three installations.

### Results

Before new writes, the test compared all rows in `public.events` and all session IDs in `public.session_facts` with the original data. All four original rows matched byte for byte as JSON. The session IDs and the application key checksum also matched. Neither restore contained the two writes from v0.2.0.

| Installation | Applied migrations | Events before new writes | Sessions before new writes | Events after new writes |
| --- | ---: | ---: | ---: | ---: |
| Original v0.1.0 at backup | 74 | 4 | 4 | No further writes |
| v0.2.0 on the original volumes | 78 | 4 | 4 | 6 |
| v0.1.0 from the online archive | 74 | 4 | 4 | 6 |
| v0.1.0 from the stopped volumes | 74 | 4 | 4 | 6 |

- Every server returned HTTP 200 and `ok` for `/healthz` and `/readyz`. The `doctor` command reported a secure database connection with TLS and a role without superuser privileges.
- Anonymous requests to `/admin` returned HTTP 302 and redirected to sign-in. The original session cookie returned HTTP 200 after the upgrade and both restores. A new administrator sign-in with a recovery link also succeeded on each server.
- One ingestion token returned HTTP 200 before revocation. After revocation, the same token returned HTTP 401 at every stage and added no rows.
- The active token returned HTTP 200 for a new request to `/v1/hooks`. The CLI sent a separate synthetic Claude Code `Stop` hook with the same token. Each request added one event and one session.
- v0.2.0 reported one outdated device. The new CLI event still recorded `0.6.2+eea4c76b17cf` in `data.client_version`. Each recovered server recorded the same client version and returned HTTP 200 for `/readyz` after ingestion.

### Release checks

The test used the published Compose files on Docker 24.0.6 with Compose 2.23.0 and PostgreSQL 17.12. Docker used the local Linux ARM64 images with the digests from the release notes. Each project used a separate port on `127.0.0.1` and synthetic data.

| Server | Image digest for `ghcr.io/geared-team/geared` | Bundled CLI |
| --- | --- | --- |
| v0.1.0 | `sha256:8c17d4072f3f86107b6da7fb7bedd2d42145ed4881433f81f951b945b6ba0271` | `0.6.2+eea4c76b17cf` |
| v0.2.0 | `sha256:6d3670115d072d406524e0f44b43b650f39f3f92e054b72030fb7377f959f7f7` | `0.6.3+bc243075642e` |

Cosign 3.1.7 verified both `RELEASE-SHA256SUMS` signatures and both image signatures against the GitHub Actions release workflow for each tag. All files in both checksum lists passed verification. Each server served the published `client.json` at `/client/latest.json`. All four client binaries per release matched their checksums. Only the macOS ARM64 binary from v0.1.0 ran in the ingestion tests.

### Recovery procedure

1. Create a synthetic administrator and two ingestion tokens on v0.1.0. Sign in and save the session cookie.
2. Send one hook with each token. Revoke the first token. Send two more hooks with CLI 0.6.2 and the active token.
3. Run the [online backup](operations.md#back-up-the-installation) and verify the archive with `bin/geared-server backup verify`. Copy the archive outside the project.
4. Stop writes and check that the database has no `geared_demo` schema. Stop the stack and save the `db`, `db_password` and `data` volumes together.
5. Start the v0.2.0 bundle with the original project name and volumes. Check history and access before sending new hooks.
6. Start only the v0.1.0 database in a fresh project. [Restore the archive](operations.md#restore-a-backup) with `docker compose run --rm --no-deps -T migrate bin/geared-server restore - < "$ARCHIVE"`. Start the v0.1.0 stack.
7. Create empty volumes in another v0.1.0 project. Restore the three stopped volumes with their original ownership. Start the stack with a fresh runtime password volume.
8. Repeat the history, access and ingestion checks on each restored server.

The test used HTTP requests for sign-in. It did not cover email delivery, external identity providers, browser interactions or other processor architectures.
