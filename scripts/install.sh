#!/usr/bin/env bash
# One-line installer: runs the newest VexOS release's installer
# (docs/adr/0018-installer.md). Works from a NixOS live ISO and on an
# installed NixOS.
#
#   curl -fsSL https://raw.githubusercontent.com/VictoryTek/VexOS/main/scripts/install.sh | sudo bash
#   curl -fsSL …/install.sh | sudo bash -s -- --role desktop --disk /dev/vda --yes …
#
# Every flag after `--` goes to `vexctl install`; `--help` lists them.
set -euo pipefail

repo="https://github.com/VictoryTek/VexOS"
tag="$(git ls-remote --tags --refs "$repo" 'v*' | sed 's|.*refs/tags/||' |
  grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n1)"
[[ -n "$tag" ]] || {
  echo "install: no VexOS release found at $repo" >&2
  exit 1
}
exec nix --extra-experimental-features 'nix-command flakes' \
  run "github:VictoryTek/VexOS/$tag#installer" -- "$@"
