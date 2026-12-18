#!/usr/bin/env bash
# A recipe that exists in the last release keeps its name and its parameter
# names and order (docs/adr/0016-vex-recipes.md): VexPortal and muscle memory
# call them.
#
#   scripts/ci/check-recipes.sh             core/vex/justfile against the newest v* tag
#   scripts/ci/check-recipes.sh OLD NEW     two justfiles
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo"

# just and jq come from the pinned nixpkgs unless already on PATH.
if ! command -v just >/dev/null || ! command -v jq >/dev/null; then
  exec nix shell --inputs-from . nixpkgs#just nixpkgs#jq -c "$0" "$@"
fi

# recipes FILE: one "name param1 param2 ..." line per public recipe.
recipes() {
  just --justfile "$1" --dump --dump-format json |
    jq -r '.recipes[] | select(.private | not) | [.name] + [.parameters[].name] | join(" ")'
}

if (($# == 2)); then
  old="$1"
  new="$2"
else
  tag="$(git tag --list 'v*' --sort=-v:refname | head -n1)"
  if [[ -z "$tag" ]] || ! git cat-file -e "$tag:core/vex/justfile" 2>/dev/null; then
    echo "recipes: no release carries core/vex/justfile yet; nothing to keep"
    exit 0
  fi
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  git show "$tag:core/vex/justfile" >"$tmp/old.just"
  old="$tmp/old.just"
  new="$repo/core/vex/justfile"
fi

new_list="$(recipes "$new")"
status=0
while read -r line; do
  [[ -z "$line" ]] && continue
  if ! grep -qxF -- "$line" <<<"$new_list"; then
    name="${line%% *}"
    echo "recipes: '$line' from the last release is missing or has other parameters (now: '$(grep -E "^$name( |\$)" <<<"$new_list" || echo absent)')" >&2
    status=1
  fi
done < <(recipes "$old")
((status == 0)) && echo "recipes: every recipe of the last release is kept"
exit "$status"
