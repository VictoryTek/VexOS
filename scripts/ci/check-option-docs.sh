#!/usr/bin/env bash
# docs/options.md matches the option declarations in core/options.nix
# (docs/adr/0010-decision-records-and-present-tense-docs.md).
#
#   scripts/ci/check-option-docs.sh [FILE]           check
#   scripts/ci/check-option-docs.sh --write [FILE]   regenerate
#
# FILE defaults to docs/options.md.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
write=0
if [[ "${1:-}" == --write ]]; then
  write=1
  shift
fi
doc="${1:-$repo/docs/options.md}"
generated="$(nix eval --raw "$repo#lib.optionDocs")"

if ((write)); then
  printf '%s\n' "$generated" >"$doc"
  echo "option-docs: wrote $doc"
  exit
fi

if ! diff -u "$doc" <(printf '%s\n' "$generated"); then
  echo "option-docs: $doc is out of date; run scripts/ci/check-option-docs.sh --write" >&2
  exit 1
fi
echo "option-docs: ok"
