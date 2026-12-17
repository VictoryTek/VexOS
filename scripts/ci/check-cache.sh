#!/usr/bin/env bash
# Every fixture system uses only the official NixOS binary cache
# (docs/adr/0015-no-hosted-binary-cache.md).
#
#   scripts/ci/check-cache.sh [FLAKE]
set -euo pipefail

flake="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"
official_key='cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY='

nix eval --json "$flake#nixosConfigurations" --apply 'cs: builtins.mapAttrs (_: c: { s = c.config.nix.settings.substituters; k = c.config.nix.settings.trusted-public-keys; }) cs' |
  jq -e --arg key "$official_key" 'to_entries | all((.value.s | all(. == "https://cache.nixos.org/")) and (.value.k | all(. == $key)))' >/dev/null ||
  {
    echo "a fixture lists a binary cache other than cache.nixos.org" >&2
    exit 1
  }
echo "cache: ok"
