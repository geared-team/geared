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
image=$(sed -n 's/^    image: \(.*@sha256:.*\)$/\1/p' compose.yaml | sort -u)
test "${image%@*}" = ghcr.io/geared-team/geared
[[ ${image##*@} =~ ^sha256:[a-f0-9]{64}$ ]]
cosign verify "${verify[@]}" "$image"
```

Stop if any command fails. Follow the installation steps in [Geared releases](releases.md) with the verified files. Keep the digest in Compose. The signed index identifies the exact Linux amd64 and arm64 images.

The signed checksum file covers the Compose bundle checksums and three CycloneDX software bills of materials (SBOMs).

- `amd64.cdx.json` and `arm64.cdx.json` list the packages that Trivy detects in each image.
- `hex.cdx.json` lists dependencies from `mix.lock`. The final images omit this file. The Hex scan does not check Git dependencies against their source commits.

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

Trivy fails the check for high or critical vulnerabilities with an available fix. Review the affected package and fixed version in the job log. Update the dependency or base image and repeat the scan. To repeat the checks locally, use Trivy 0.77.0 and Docker.

```bash
scripts/scan-vulnerabilities fs mix.lock
docker build -t geared:local .
scripts/scan-vulnerabilities image --image-src docker geared:local
```
