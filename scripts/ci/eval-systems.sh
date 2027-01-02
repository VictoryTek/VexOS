#!/usr/bin/env bash
# Evaluate all fixture systems and flake checks purely.
#
#   scripts/ci/eval-systems.sh [FLAKE]   prints "<name> <role> <drvPath>"
# Checks use "-" in the role column.
set -euo pipefail

flake="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"

# Memory grows with every system one evaluation holds, and all of them together
# exhaust a CI runner: each batch gets its own process.
#
#   batched ATTRSET FUNCTION: {name = FUNCTION member} for every member, as JSON
#   objects of up to 8.
batched() {
  local names batches batch
  # vm-desktop and vm-secrets have their own CI jobs only.
  names="$(nix eval --json "$flake#$1" \
    --apply 'cs: builtins.attrNames (removeAttrs cs [ "vm-desktop" "vm-secrets" ])')"
  batches="$(jq -c 'range(0; length; 8) as $i | .[$i:$i + 8]' <<<"$names")"
  while read -r batch; do
    nix eval --json "$flake#$1" --apply \
      "s: builtins.listToAttrs (map (n: { name = n; value = ($2) s.\${n}; }) (builtins.fromJSON ''$batch''))"
  done <<<"$batches"
}

batched nixosConfigurations \
  'c: { role = c.config.vexos.role; drv = c.config.system.build.toplevel.drvPath; }' |
  jq -r 'to_entries[] | "\(.key) \(.value.role) \(.value.drv)"'

batched checks.x86_64-linux 'c: c.drvPath' |
  jq -r 'to_entries[] | "\(.key) - \(.value)"'
