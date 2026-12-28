# Verify a Geared release

Use Bash, the GitHub CLI, Cosign 3 and GNU sha256sum. Start in an empty directory. Set `TAG` to the expected GitHub tag, including the initial `v`. Get the tag from a trusted source.

```bash
set -euo pipefail
repo=geared-team/geared
identity="https://github.com/$repo/.github/workflows/image.yml@refs/tags/${TAG:?Set TAG}"
verify=(--certificate-identity "$identity" --certificate-oidc-issuer https://token.actions.githubusercontent.com)
gh release download "$TAG" --repo "$repo"
cosign verify-blob "${verify[@]}" --bundle release.sigstore.json RELEASE-SHA256SUMS
sha256sum -c RELEASE-SHA256SUMS
sha256sum -c SHA256SUMS
image=$(sed -n 's/^    image: \(ghcr\.io\/geared-team\/geared@sha256:.*\)$/\1/p' compose.yaml | sort -u)
test "${image%@*}" = ghcr.io/geared-team/geared
[[ ${image##*@} =~ ^sha256:[a-f0-9]{64}$ ]]
cosign verify "${verify[@]}" "$image"
```

Stop if any command fails. Follow the installation steps in [Geared releases](releases.md) with the verified files. Keep the digest in Compose. The signed index identifies the exact Linux amd64 and arm64 images.

## Inspect the software bill of materials

The signed checksum file covers the Compose bundle checksums, three CycloneDX inventories and two notice files.

- `amd64.cdx.json` and `arm64.cdx.json` identify each platform image by digest. Each file lists the installed Debian packages, server dependencies, browser assets and four bundled CLI builds.
- `amd64.NOTICES.txt` and `arm64.NOTICES.txt` contain the license texts and notices for the corresponding image.
- `hex.cdx.json` lists dependencies from `mix.lock`. The lock file also contains packages that the release excludes. The Hex scan does not verify Git dependencies against their source commits.

Community administrators can open **Settings > Instance > About**. This page shows the installed version and the local server, browser and bundled CLI files. A checkout without CLI binaries has no CLI files.

The release workflow attaches a signed CycloneDX attestation to each platform digest in GHCR. Use the verified image index from the previous procedure. Run these commands with Docker Buildx and jq.

```bash
docker buildx imagetools inspect "$image" --raw > index.json
for arch in amd64 arm64; do
  digest=$(jq -er --arg arch "$arch" '.manifests[] | select(.platform.architecture == $arch).digest' index.json)
  jq -e --arg sha "${digest#sha256:}" 'any(.metadata.component.hashes[]; .alg == "SHA-256" and .content == $sha)' "$arch.cdx.json"
  cosign verify-attestation "${verify[@]}" --type cyclonedx "${image%@*}@$digest" >/dev/null
done
```

## Review dependency changes

The Community build checks the release manifest against the installed applications. It checks browser inputs against reviewed sources and license files. The image check compares the Trivy package list with the Debian package database.

Review any new terms before changing the license lists or checksums. For Debian, compare the changed copyright file with the previous text in `/usr/share/doc/<package>/copyright`. Update `scripts/debian-copyright.sha256` after review.

Use Geared CLI 0.6.2 or later. Verify its signature and checksums with the CLI release instructions. Pin its version and manifest checksum in `.github/client.json`. The downloader rejects builds without inventory and notice checksums. The server installer verifies the notices and saves them in `~/.local/share/geared/NOTICES.txt`.

## Review the distribution

Review the files that recipients receive. A package inventory alone cannot show whether recipients have the required notices and source access.

1. Record the version, first publication date, signed image digests and CLI version. Check the [edition licenses](editions.md#build-and-license).
2. Inspect both signed Community images. Check the server license, notices and CLI license. Confirm that neither image contains compiled Cloud modules or Cloud migrations.
3. Compare the server notices with the exact Erlang, Elixir and Hex sources. Check license text in README files and separate data notices. Include the Dayoff data terms and the IDNA, Telemetry and Telemetry Poller credits.
4. Check the browser notices for Phoenix, Phoenix HTML, LiveView, Heroicons, Topbar and Tailwind. Keep the font notices with the distributed fonts.
5. Match each Debian binary to its source package and version. Verify that recipients can obtain the corresponding source for the shipped versions. Include Bash, Coreutils and glibc in the review.
6. Check all four CLI builds against the pinned manifest. Check notices for certificate data and binary dependencies. Verify the notices for direct downloads, Homebrew and the server installer separately.
7. Verify the signed checksums and platform inventories with the procedures above. Record the evidence for each architecture. Review unresolved license and source questions with counsel before publication.

The [December distribution review](archive/distribution-review.md) records the package list, missing notices and later local checks. It did not verify both signed release images.

Repository visibility requires a separate decision. A Community image excludes Cloud code, but a source archive can still contain it. Review the [publication record](archive/publication-review.md) for earlier Git objects, workflow logs and artifacts. Get the repository owner's approval before changing visibility.

## Configure publication

The official Community image is `ghcr.io/geared-team/geared`. Only protected version tags in the public `geared-team/geared` repository can start publication.

1. Keep `RELEASE_ENABLED` off until you configure the [release controls](releases.md).
2. Allow the repository to create container packages in the organization. For an existing `geared` package, grant the repository write access under **Manage Actions access**.
3. Set `RELEASE_ENABLED=true` and create the reviewed version tag. Both staging jobs and the publish job use `GITHUB_TOKEN` with `packages: write`.
4. After the first staging push, check the visibility of the `geared` package. Review its contents before you make it public. Keep `geared-community-preview` private.
5. If the visibility check stopped publication, rerun only the failed jobs after you make the package public.

The publish job uses GitHub OpenID Connect to sign the index and checksums through Sigstore. It verifies both signatures before it creates the numeric tag. Sigstore records the signing events in a public transparency log.

The workflow serializes releases and checks all package versions before tagging. It stops if the version exists or the lookup fails. Another writer could still change the tag between the check and the push. Restrict package writers and install by digest. If a run stops after tagging, inspect the published digest before recovery. Do not reuse the version.

## Vulnerability checks

Pull requests, pushes to main, daily runs and manual branch runs scan Hex dependencies and a local checkout image. These scans work in private repositories without release credentials. Release tags run the dependency check and scan each native image before staging. The daily build checks current source and base packages. It does not rescan previous releases.

CI also runs `mix hex.audit` to check for retired packages and Hex security advisories. Run this check when you update the lock file.

Gitleaks 8.30.1 scans the changes and commit messages in the history of the current branch. Run `gitleaks git --log-opts="HEAD -m" --redact=100 --ignore-gitleaks-allow .` in a full clone. To check messages, run `git log --format=%B HEAD | gitleaks stdin --redact=100 --ignore-gitleaks-allow`. The two fingerprints in `.gitleaksignore` cover only the original Phoenix keys for development and tests. The scan still checks later changes to both files. For pull requests, CI uses the exclusions from the target branch.

Trivy scans the source and the Community image for secrets and configuration errors. The checks stop for detected secrets and configuration findings with high, critical or unknown severity. Review lower severity findings in the job log.

Trivy fails the check for high or critical vulnerabilities with an available fix. Review the affected package and fixed version in the job log. Update the dependency or base image and repeat the scan. To repeat the checks locally, use Trivy 0.77.0 and Docker.

```bash
scripts/scan-security fs
scripts/scan-vulnerabilities fs mix.lock
docker build -t geared:local .
scripts/scan-security image geared:local
scripts/scan-vulnerabilities image --image-src docker geared:local
```
