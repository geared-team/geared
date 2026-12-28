#!/usr/bin/env bash
set -euo pipefail

version=$(jq -er .version .github/client.json)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+\+[a-f0-9]{12}$ ]]
base=https://github.com/geared-team/geared-cli/releases/download/v${version%+*}
manifest=$(jq -er .manifest_sha256 .github/client.json) || { echo "Pin the CLI manifest checksum before release." >&2; exit 1; }
[[ $manifest =~ ^[a-f0-9]{64}$ ]]
mkdir -p priv
test ! -e priv/client
dl=$(mktemp -d priv/.client.XXXXXXXX)
trap 'rm -rf "$dl"' EXIT

(
  cd "$dl"
  fetch() {
    local file=$1 checksum=$2
    [[ $checksum =~ ^[a-f0-9]{64}$ ]]
    curl -fsSL --retry 3 "$base/$file" -o "$file"
    test -s "$file"
    echo "$checksum  $file" | sha256sum -c -
  }
  fetch latest.json "$manifest"
  jq -e --arg version "$version" '.version == $version and (.targets | length == 4)' latest.json >/dev/null
  fetch CLI-LICENSE "$(jq -er .license_sha256 latest.json)"
  for target in {aarch64,x86_64}-{apple-darwin,unknown-linux-musl}; do
    file=geared-$target
    sum=$(jq -er --arg t "$target" '.targets[$t] | select(.file == "geared-" + $t) | .sha256' latest.json)
    fetch "$file" "$sum"
    fetch "$target.cdx.json" "$(jq -er --arg t "$target" '.targets[$t].sbom_sha256' latest.json)"
    fetch "$target.NOTICES.txt" "$(jq -er --arg t "$target" '.targets[$t].notices_sha256' latest.json)"
    jq -e --arg sha "$sum" --arg target "$target" '
      .bomFormat == "CycloneDX" and .specVersion == "1.6" and
      any(.metadata.component.properties[]; .name == "geared:target" and .value == $target) and
      any(.metadata.component.hashes[]; .alg == "SHA-256" and .content == $sha)
    ' "$target.cdx.json" >/dev/null
  done
)
mv "$dl" priv/client
