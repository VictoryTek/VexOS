#!/usr/bin/env bash
# Evaluate every fixture system and every isolation check, purely.
#
#   scripts/ci/eval-systems.sh [FLAKE]   prints "<name> <drvPath>" per system
set -euo pipefail

flake="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"

nix eval --json "$flake#nixosConfigurations" --apply 'cs: builtins.mapAttrs (_: c: { role = c.config.vexos.role; drv = c.config.system.build.toplevel.drvPath; }) cs' |
  jq -r 'to_entries[] | "\(.key) \(.value.role) \(.value.drv)"'

nix eval --json "$flake#checks.x86_64-linux" --apply 'cs: builtins.mapAttrs (_: c: c.drvPath) (removeAttrs cs [ "vm-desktop" "vm-secrets" ])' |
  jq -r 'to_entries[] | "\(.key) - \(.value)"'

# Every system trusts the garnix binary cache (ADR 0014).
key='cache.garnix.io:CTFPyKSLcx5RMJKfLo5EEPUObbA78b0YQ2DTCJXqr9g='
nix eval --json "$flake#nixosConfigurations" --apply 'cs: builtins.mapAttrs (_: c: { s = c.config.nix.settings.substituters; k = c.config.nix.settings.trusted-public-keys; }) cs' |
  jq -e --arg key "$key" 'to_entries | all(.value.s | index("https://cache.garnix.io")) and all(.value.k | index($key))' >/dev/null ||
  { echo "a fixture lacks the garnix cache substituter or key" >&2; exit 1; }
