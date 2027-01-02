# The Craft apps (Wordcraft, GridCraft, PdfCraft, PhotoCraft, ...) ship only as
# `.flatpak` bundles attached to GitHub releases, with no Flatpak remote. This
# fetches each pinned bundle; core/flatpak.nix installs them through nix-flatpak.
# Versions and hashes live in pins.json, bumped by
# .github/workflows/update-craft-apps-daily.yml.
#
# A pin is `<name>`: { version, hash } with optional `owner` (default storytold)
# and `appId` (default ai.storyteller.<name>). The repo name must match the asset
# prefix `<name>-<version>-linux-x86_64.flatpak`. A `cliHash` is the hash of the
# command-line tarball in the same release (../craft-clis): bump it too.
{ lib, fetchurl }:
let
  pins = builtins.fromJSON (builtins.readFile ./pins.json);
in
lib.mapAttrs (name: pin: {
  appId = pin.appId or "ai.storyteller.${name}";
  inherit (pin) version hash;
  bundle = fetchurl {
    url = "https://github.com/${pin.owner or "storytold"}/${name}/releases/download/v${pin.version}/${name}-${pin.version}-linux-x86_64.flatpak";
    inherit (pin) hash;
  };
}) pins
