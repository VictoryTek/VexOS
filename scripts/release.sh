#!/usr/bin/env bash
# Prepare a release: set the version and the template's pin to it. Review and
# merge the result, then tag the merge commit; the tag starts the release
# workflow (.github/workflows/release.yml). Pushes nothing.
#
#   scripts/release.sh VERSION      e.g. scripts/release.sh 0.2.0
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
version="${1:?usage: scripts/release.sh VERSION (e.g. 0.2.0)}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "release: '$version' is not MAJOR.MINOR.PATCH" >&2
  exit 1
}

sed -i "0,/^version = \".*\"$/s//version = \"$version\"/" "$repo/vexctl/Cargo.toml"
sed -i "s#^\( *inputs\.vexos\.url = \"github:VictoryTek/VexOS\)[^\"]*\";#\1/v$version\";#" "$repo/template/flake.nix"
sed -i "s/^\( *version = \"\).*\(\";\)$/\1$version\2/" "$repo/vexctl/package.nix"
sed -i "/^name = \"vexctl\"$/{n;s/^version = \".*\"$/version = \"$version\"/}" "$repo/vexctl/Cargo.lock"
"$repo/scripts/ci/check-release.sh"
echo "release: now commit, merge, then: git tag v$version <merge commit> && git push origin v$version"
echo "release: after tagging, point tests/vm/previous-release.json at the new tag (rev and narHash: nix flake prefetch --json github:VictoryTek/VexOS/v$version)"
