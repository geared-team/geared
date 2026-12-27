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
  curl -fsSL --retry 3 "$base/latest.json" -o latest.json
  echo "$manifest  latest.json" | sha256sum -c -
  jq -e --arg version "$version" '.version == $version and (.targets | length == 4)' latest.json >/dev/null
  for target in {aarch64,x86_64}-{apple-darwin,unknown-linux-musl}; do
    file=geared-$target
    sum=$(jq -er --arg t "$target" '.targets[$t] | select(.file == "geared-" + $t) | .sha256' latest.json)
    curl -fsSL --retry 3 "$base/$file" -o "$file"
    echo "$sum  $file" | sha256sum -c -
  done
)
mv "$dl" priv/client
