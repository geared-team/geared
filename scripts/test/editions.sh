#!/bin/sh
# Compare the packaged modules after switching editions without cleaning the build.
set -eu
cd "$(dirname "$0")/../.."
export MIX_ENV=prod
unset GEARED_EDITION
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

check_release() {
  name=$1
  mix release --path "$tmp/$name"
  cmp LICENSE "$tmp/$name/LICENSE"
  cmp NOTICE "$tmp/$name/NOTICE"
  if [ "$name" = cloud ]; then
    cmp cloud/LICENSE "$tmp/$name/cloud/LICENSE"
  else
    test ! -e "$tmp/$name/cloud/LICENSE"
  fi
  set -- "$tmp/$name"/lib/geared-*/ebin
  dir=$1
  test -f "$dir/Elixir.Geared.Application.beam"
  for file in cloud/priv/repo/migrations/*.exs; do
    packaged="$dir/../priv/repo/migrations/${file##*/}"
    if [ "$name" = cloud ]; then
      cmp "$file" "$packaged"
    else
      test ! -e "$packaged"
    fi
  done
  (cd "$dir" && printf '%s\n' *.beam | LC_ALL=C sort) > "$tmp/$name.modules"
  printf "%s: %d modules\n" "$name" "$(wc -l < "$tmp/$name.modules")"
}

check_release default
export GEARED_EDITION=cloud
check_release cloud
export GEARED_EDITION=community
check_release community

diff -u "$tmp/default.modules" "$tmp/community.modules"
grep -Fx 'Elixir.GearedCloud.beam' "$tmp/cloud.modules"
grep -vE '[.]GearedCloud[.]' "$tmp/cloud.modules" > "$tmp/shared.modules"
diff -u "$tmp/community.modules" "$tmp/shared.modules"
echo "Only the Cloud release contains GearedCloud."
