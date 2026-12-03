#!/bin/sh
# Puts the Geared client of the newest release of geared-team/geared-cli in
# priv/client: the binaries and latest.json, after a check of each SHA-256.
# The image serves them at /install.sh and /client/. Exits 1 when a step
# fails, and then priv/client stays empty. Needs GH_TOKEN.
set -eu

dl="$(mktemp -d)"
trap 'rm -rf "$dl"' EXIT

gh release download --repo geared-team/geared-cli --dir "$dl" \
  --pattern latest.json --pattern 'geared-*-apple-darwin' --pattern 'geared-*-linux-musl'
[ "$(jq '.targets | length' "$dl/latest.json")" -eq 4 ]
(cd "$dl" && jq -r '.targets[] | "\(.sha256)  \(.file)"' latest.json | sha256sum --check --strict)

mkdir -p priv/client
mv "$dl"/latest.json "$dl"/geared-* priv/client/
jq -r .version priv/client/latest.json
