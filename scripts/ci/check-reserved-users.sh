#!/usr/bin/env bash
# core/reserved-users.json, the login names vexos.user.name refuses, matches the
# accounts VexOS systems declare (docs/adr/0003-host-state-in-one-json-file.md).
#
#   scripts/ci/check-reserved-users.sh           check
#   scripts/ci/check-reserved-users.sh --write   regenerate core/reserved-users.json
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
list="$repo/core/reserved-users.json"
generated="$(nix eval --json "$repo#lib.reservedUserNames" | jq 'sort')"

if [[ "${1:-}" == --write ]]; then
  printf '%s\n' "$generated" >"$list"
  echo "reserved users: wrote $list"
  exit
fi

if ! diff -u "$list" <(printf '%s\n' "$generated"); then
  echo "reserved users: $list is out of date; run scripts/ci/check-reserved-users.sh --write, then scripts/ci/check-schema.sh --write" >&2
  exit 1
fi
echo "reserved users: ok"
