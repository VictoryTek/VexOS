#!/usr/bin/env bash
# Hosts follow release tags: the wrapper template pins vexos to the tag of the
# version in vexctl/Cargo.toml (docs/adr/0013-releases-and-fleet.md).
#
#   scripts/ci/check-release.sh [TEMPLATE]   the pin matches the Cargo version
#   scripts/ci/check-release.sh --tag TAG    TAG is that version's tag
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
version="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$repo/vexctl/Cargo.toml" | head -n1)"
want="v$version"

if [[ "${1:-}" == --tag ]]; then
  if [[ "${2:-}" != "$want" ]]; then
    echo "release: tag '${2:-}' is not $want, the version in vexctl/Cargo.toml" >&2
    exit 1
  fi
  echo "release: tag $want matches vexctl/Cargo.toml"
  exit
fi

template="${1:-$repo/template/flake.nix}"
pkg="$(sed -n 's/^ *version = "\(.*\)";$/\1/p' "$repo/vexctl/package.nix" | head -n1)"
if [[ "$pkg" != "$version" ]]; then
  echo "release: vexctl/package.nix has version $pkg but vexctl/Cargo.toml has $version" >&2
  exit 1
fi
url="$(sed -n 's/^ *inputs\.vexos\.url = "\(.*\)";$/\1/p' "$template")"
if [[ "$url" != "github:VictoryTek/VexOS/$want" ]]; then
  echo "release: $template pins vexos to '$url'; it must be github:VictoryTek/VexOS/$want" >&2
  exit 1
fi
echo "release: template pins vexos to $want"
