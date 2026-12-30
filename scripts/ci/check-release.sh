#!/usr/bin/env bash
# Hosts follow release tags: the wrapper template pins vexos to the tag of the
# version in vexctl/Cargo.toml (docs/adr/0013-releases-and-fleet.md).
#
#   scripts/ci/check-release.sh [TEMPLATE]   the pin matches the Cargo version,
#                                            and the upgrade test's is current
#   scripts/ci/check-release.sh --tag TAG    TAG is that version's tag
#   scripts/ci/check-release.sh --previous FILE [VERSION]
#       FILE (tests/vm/previous-release.json) names the newest release tag below
#       the version, or the version's own once it is tagged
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

previous() {
  local file="$1" tag rev newest
  tag="$(sed -n 's/^ *"tag": "\(.*\)",$/\1/p' "$file")"
  rev="$(sed -n 's/^ *"rev": "\(.*\)",$/\1/p' "$file")"
  # The highest tag that sorts before the version being worked on.
  newest="$({
    git -C "$repo" tag --list 'v*' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | grep -vxF "$want" || true
    echo "$want"
  } | sort -V | sed -n "/^${want//./\\.}\$/q;p" | tail -n1)"
  if [[ -z "$newest" ]]; then
    echo "release: no release tag below $want here; $file is not checked"
  elif [[ "$tag" != "$newest" && "$tag" != "$want" ]]; then
    echo "release: $file pins $tag but the last release is $newest; set its tag, rev and narHash" >&2
    echo "release: (nix flake prefetch --json github:VictoryTek/VexOS/$newest)" >&2
    return 1
  fi
  if [[ "$rev" != "$(git -C "$repo" rev-parse --verify --quiet "$tag^{commit}" || echo "$rev")" ]]; then
    echo "release: $file has rev $rev, which is not the commit of $tag" >&2
    return 1
  fi
  echo "release: the upgrade test starts from $tag"
}

if [[ "${1:-}" == --previous ]]; then
  want="v${3:-$version}"
  previous "${2:?usage: check-release.sh --previous FILE [VERSION]}"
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
if (($# == 0)); then
  previous "$repo/tests/vm/previous-release.json"
fi
