#!/usr/bin/env bash
# Each lint must reject the broken trees in tests/lint/; a lint that passes
# everything enforces nothing.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
status=0

expect_fail() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "test-lints: $what passed but must fail" >&2
    status=1
  else
    echo "test-lints: $what rejected, as expected"
  fi
}

for case in cross-import cross-force force-cap activation; do
  expect_fail "lint on tests/lint/$case" "$repo/scripts/ci/lint.sh" "$repo/tests/lint/$case"
done
expect_fail "template lint on tests/lint/template-logic.nix" \
  "$repo/scripts/ci/check-template.sh" lint "$repo/tests/lint/template-logic.nix"
expect_fail "doc-refs on tests/lint/broken-link.md" \
  "$repo/scripts/ci/check-doc-refs.sh" "$repo/tests/lint/broken-link.md"

exit "$status"
