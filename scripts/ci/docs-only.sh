#!/usr/bin/env bash
# Does this change touch only documentation? CI then skips the VM tests
# (docs/adr/0009-ci-builds-and-tests.md).
#
#   scripts/ci/docs-only.sh BASE_REF [REPO_DIR]
#
# Exits 0 when every file changed since BASE_REF is under docs/ or ends in .md.
# Exits non-zero otherwise, including for an empty change or an unknown base.
set -euo pipefail

base="${1:?usage: docs-only.sh BASE_REF [REPO_DIR]}"
repo="${2:-$(cd "$(dirname "$0")/../.." && pwd)}"

# --no-renames lists both ends of a move, so code moved into docs/ counts.
files="$(git -C "$repo" diff --no-renames --name-only "$base...HEAD" --)"
[[ -n $files ]] && ! grep -qvE '^docs/|\.md$' <<<"$files"
