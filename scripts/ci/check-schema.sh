#!/usr/bin/env bash
# schema/vexos.schema.json matches the option declarations, every fixture
# passes it, and every file in tests/schema-invalid/ fails it
# (docs/adr/0003-host-state-in-one-json-file.md).
#
#   scripts/ci/check-schema.sh           check
#   scripts/ci/check-schema.sh --write   regenerate schema/vexos.schema.json
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
schema="$repo/schema/vexos.schema.json"
generated="$(nix eval --json "$repo#lib.schema" | jq -S .)"

if [[ "${1:-}" == --write ]]; then
  printf '%s\n' "$generated" >"$schema"
  echo "schema: wrote $schema"
  exit
fi

if ! diff -u "$schema" <(printf '%s\n' "$generated"); then
  echo "schema: $schema is out of date; run scripts/ci/check-schema.sh --write" >&2
  exit 1
fi

validate() {
  nix shell --inputs-from "$repo" nixpkgs#check-jsonschema -c \
    check-jsonschema --schemafile "$schema" "$@"
}

validate "$repo"/tests/fixtures/*/vexos.json

for bad in "$repo"/tests/schema-invalid/*.json; do
  if validate "$bad" >/dev/null 2>&1; then
    echo "schema: $bad should fail validation but passed" >&2
    exit 1
  fi
done
echo "schema: ok"
