#!/usr/bin/env bash
# The installed wrapper is the shipped template, unchanged and free of logic
# (docs/adr/0002-one-build-path.md).
#
#   scripts/ci/check-template.sh lint [FILE]   static checks only
#   scripts/ci/check-template.sh               static checks, then evaluate the
#                                              template with every fixture
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
max_lines=12

lint() {
  local file="$1" lines
  lines="$(wc -l <"$file")"
  if ((lines > max_lines)); then
    echo "template: $file has $lines lines, the limit is $max_lines" >&2
    return 1
  fi
  if grep -nwE 'let|if|then|else|import|builtins|pathExists|with|rec' "$file" >&2; then
    echo "template: $file contains logic; it may only call vexos.lib.mkVexosSystem" >&2
    return 1
  fi
  if [[ "$(grep -c 'mkVexosSystem' "$file")" -ne 1 ]]; then
    echo "template: $file must call vexos.lib.mkVexosSystem exactly once" >&2
    return 1
  fi
}

if [[ "${1:-}" == lint ]]; then
  lint "${2:-$repo/template/flake.nix}"
  exit
fi

lint "$repo/template/flake.nix"

for fixture in "$repo"/tests/fixtures/*/; do
  name="$(basename "$fixture")"
  host="$(mktemp -d)"
  trap 'rm -r "$host"' EXIT
  cp "$repo/template/flake.nix" "$host/flake.nix"
  cp "$fixture/vexos.json" "$host/vexos.json"
  cp "$fixture/hardware.nix" "$host/hardware-configuration.nix"
  drv="$(nix eval --raw --no-write-lock-file --quiet \
    --override-input vexos "git+file://$repo?shallow=1" \
    "path:$host#nixosConfigurations.vexos.config.system.build.toplevel.drvPath")"
  want="$(nix eval --raw "$repo#nixosConfigurations.$name.config.system.build.toplevel.drvPath")"
  if [[ "$drv" != "$want" ]]; then
    echo "template: $name builds $drv through the template but $want as a fixture; the two paths have drifted" >&2
    exit 1
  fi
  echo "template: $name -> $drv (same as the fixture)"
  rm -r "$host"
  trap - EXIT
done
