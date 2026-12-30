#!/usr/bin/env bash
# One-line installer: runs the newest published VexOS release's installer
# (docs/adr/0018-installer.md). Works from a NixOS live ISO and on an
# installed NixOS.
#
#   curl -fsSL https://raw.githubusercontent.com/VictoryTek/VexOS/main/scripts/install.sh | sudo bash
#   curl -fsSL …/install.sh | sudo bash -s -- --role desktop --disk /dev/vda --yes …
#
# Every flag after `--` goes to `vexctl install`; `--help` lists them.
set -euo pipefail

# Published releases only: a release exists once CI passed on its tag
# (docs/releasing.md), so a bare tag is never picked.
releases="${VEXOS_RELEASES_URL:-https://api.github.com/repos/VictoryTek/VexOS/releases?per_page=100}"
list="$(mktemp)"
trap 'rm -f "$list"' EXIT
curl --fail --silent --show-error --location --max-time 30 --output "$list" "$releases" || {
  echo "install: cannot read the release list at $releases; nothing changed" >&2
  exit 1
}
# Nix reads the list because a live ISO has no JSON tool of its own.
# shellcheck disable=SC2016  # the expression is Nix, not shell
tag="$(VEXOS_RELEASE_LIST="$list" nix --extra-experimental-features nix-command eval --impure --raw --expr '
  let
    all = builtins.fromJSON (builtins.readFile (builtins.getEnv "VEXOS_RELEASE_LIST"));
    published = builtins.filter (r: !r.draft && !r.prerelease) all;
    stable = builtins.filter (t: builtins.match "v[0-9]+\\.[0-9]+\\.[0-9]+" t != null) (map (r: r.tag_name) published);
  in
  builtins.foldl'\'' (a: t: if a == "" || builtins.compareVersions t a > 0 then t else a) "" stable
')" || tag=""
[[ -n "$tag" ]] || {
  echo "install: no published VexOS release in $releases; nothing changed" >&2
  exit 1
}
rm -f "$list"
exec nix --extra-experimental-features 'nix-command flakes' \
  run "github:VictoryTek/VexOS/$tag#installer" -- "$@"
