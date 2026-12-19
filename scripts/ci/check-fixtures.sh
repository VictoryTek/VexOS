#!/usr/bin/env bash
# Every role, GPU and platform value in the schema has a fixture in
# tests/fixtures/ (docs/adr/0004-composable-settings.md).
# A fixture counts only for a value it sets explicitly.
#
#   scripts/ci/check-fixtures.sh [SCHEMA [FIXTURES_DIR]]
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
schema="${1:-$repo/schema/vexos.schema.json}"
fixtures="${2:-$repo/tests/fixtures}"
status=0

for key in role gpu platform; do
  mapfile -t values < <(jq -r --arg k "$key" '.properties[$k].enum[]' "$schema")
  mapfile -t used < <(
    for f in "$fixtures"/*/vexos.json; do
      jq -r --arg k "$key" '.[$k] // empty' "$f"
    done | sort -u
  )
  for value in "${values[@]}"; do
    if ! printf '%s\n' "${used[@]}" | grep -qxF -- "$value"; then
      echo "fixtures: no fixture in ${fixtures#"$repo"/} sets $key = $value (docs/adr/0004-composable-settings.md)" >&2
      status=1
    fi
  done
done

[[ "$status" -eq 0 ]] && echo "fixtures: ok"
exit "$status"
