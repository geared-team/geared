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
  if [ "$name" = cloud ]; then
    cmp cloud/priv/repo/baseline.sql "$dir/../priv/repo/baseline.sql"
  else
    cmp priv/repo/baseline.sql "$dir/../priv/repo/baseline.sql"
  fi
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
# These modules compile only in Community.
for module in Geared.Accounts.TeamConfig Geared.Demo GearedWeb.DemoController; do
  echo "Elixir.$module.beam"
done > "$tmp/community-only.modules"
cat "$tmp/shared.modules" "$tmp/community-only.modules" | LC_ALL=C sort > "$tmp/expected.modules"
diff -u "$tmp/community.modules" "$tmp/expected.modules"
echo "Only the Cloud release contains GearedCloud."
