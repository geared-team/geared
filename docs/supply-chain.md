# Verify a Geared release

Use Bash, the GitHub CLI, Cosign 3 and GNU sha256sum. Start in an empty directory. Set `TAG` to the expected GitHub tag, including the initial `v`. Set `DOCKERHUB_NAMESPACE` to the expected Docker Hub organization. Get both values from a trusted source.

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
test "${image%@*}" = "${DOCKERHUB_NAMESPACE:?Set DOCKERHUB_NAMESPACE}/geared"
[[ ${image##*@} =~ ^sha256:[a-f0-9]{64}$ ]]
cosign verify "${verify[@]}" "$image"
```

Stop if any command fails. Follow the installation steps in [Geared releases](releases.md) with the verified files. Keep the digest in Compose. The signed index identifies the exact Linux amd64 and arm64 images.

The signed checksum file covers the Compose bundle checksums and three CycloneDX software bills of materials (SBOMs).

- `amd64.cdx.json` and `arm64.cdx.json` list the packages that Trivy detects in each image.
- `hex.cdx.json` lists dependencies from `mix.lock`. The final images omit this file. The Hex scan does not check Git dependencies against their source commits.

## Configure publication

Keep `RELEASE_ENABLED` off until the [release controls](releases.md) and Docker Hub organization are ready.

1. Create the public `geared` repository in the Docker Hub organization.
2. Set the GitHub repository variable `DOCKERHUB_NAMESPACE` to the organization name only.
3. Set the GitHub repository variable `DOCKERHUB_USERNAME` to the login name for the token.
4. Store `DOCKERHUB_TOKEN` in the GitHub `release` environment. Grant read and write access to the organization's `geared` repository.

The release check requires both variables. It has no default account. Only protected version tags in the public `geared-team/geared` repository can start publication. The publish job uses GitHub OpenID Connect to sign the index and checksums through Sigstore. It verifies both signatures before it creates the numeric Docker Hub tag. Sigstore records the signing events in a public transparency log.

## Vulnerability checks

Pull requests, pushes to main, daily runs and manual branch runs scan Hex dependencies and a local checkout image. These scans work in private repositories without release credentials. Release tags run the dependency check and scan each native image before staging. The daily build checks current source and base packages. It does not rescan previous releases.

Trivy fails the check for high or critical vulnerabilities with an available fix. Review the affected package and fixed version in the job log. Update the dependency or base image and repeat the scan. To repeat the checks locally, use Trivy 0.77.0 and Docker.

```bash
scripts/scan-vulnerabilities fs mix.lock
docker build -t geared:local .
scripts/scan-vulnerabilities image --image-src docker geared:local
```
