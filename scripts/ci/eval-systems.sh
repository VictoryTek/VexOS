#!/usr/bin/env bash
# Evaluate all fixture systems, isolation checks and GPU display checks purely.
#
#   scripts/ci/eval-systems.sh [FLAKE]   prints "<name> <role> <drvPath>"
# Checks use "-" in the role column.
set -euo pipefail

flake="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"

nix eval --json "$flake#nixosConfigurations" --apply 'cs: builtins.mapAttrs (_: c: { role = c.config.vexos.role; drv = c.config.system.build.toplevel.drvPath; }) cs' |
  jq -r 'to_entries[] | "\(.key) \(.value.role) \(.value.drv)"'

nix eval --json "$flake#checks.x86_64-linux" --apply 'cs: builtins.mapAttrs (_: c: c.drvPath) (removeAttrs cs [ "vm-desktop" "vm-secrets" ])' |
  jq -r 'to_entries[] | "\(.key) - \(.value)"'
