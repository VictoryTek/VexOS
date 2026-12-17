#!/usr/bin/env bash
# Every fixture system trusts the garnix binary cache (docs/adr/0014-garnix-binary-cache.md).
#
#   scripts/ci/check-cache.sh [FLAKE]
set -euo pipefail

flake="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"
key='cache.garnix.io:CTFPyKSLcx5RMJKfLo5EEPUObbA78b0YQ2DTCJXqr9g='

nix eval --json "$flake#nixosConfigurations" --apply 'cs: builtins.mapAttrs (_: c: { s = c.config.nix.settings.substituters; k = c.config.nix.settings.trusted-public-keys; }) cs' |
  jq -e --arg key "$key" 'to_entries | all(.value.s | index("https://cache.garnix.io")) and all(.value.k | index($key))' >/dev/null ||
  {
    echo "a fixture lacks the garnix cache substituter or key" >&2
    exit 1
  }
echo "cache: ok"
