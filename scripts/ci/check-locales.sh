#!/usr/bin/env bash
# core/locales.json, the values vexos.locale accepts, matches the pinned glibc.
# NixOS builds a locale as `<name>/UTF-8`, so the names are those of SUPPORTED
# listed that way, plus C, which NixOS does not build.
#
#   scripts/ci/check-locales.sh           check
#   scripts/ci/check-locales.sh --write   regenerate core/locales.json
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
list="$repo/core/locales.json"
glibc="$(nix build --no-link --print-out-paths --inputs-from "$repo" nixpkgs#glibcLocales)"
# Assigned first, so a missing SUPPORTED stops the script.
names="$(sed -n 's|^\([^ /#]*\)/UTF-8 .*|\1|p' "$glibc/share/i18n/SUPPORTED")"
[[ -n "$names" ]] || {
  echo "locales: no UTF-8 names in $glibc/share/i18n/SUPPORTED" >&2
  exit 1
}
generated="$(printf '%s\nC\n' "$names" | LC_ALL=C sort -u | jq -R . | jq -s .)"

if [[ "${1:-}" == --write ]]; then
  printf '%s\n' "$generated" >"$list"
  echo "locales: wrote $list"
  exit
fi

if ! diff -u "$list" <(printf '%s\n' "$generated"); then
  echo "locales: $list is out of date; run scripts/ci/check-locales.sh --write, then scripts/ci/check-schema.sh --write" >&2
  exit 1
fi
echo "locales: ok"
