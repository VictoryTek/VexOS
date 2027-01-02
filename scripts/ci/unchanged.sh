#!/usr/bin/env bash
# Would BASE_REF and HEAD_REF build the same thing? CI then skips that build or
# VM test on a pull request (docs/adr/0009-ci-builds-and-tests.md).
#
#   scripts/ci/unchanged.sh ATTR BASE_REF HEAD_REF [REPO_DIR]
#
# Exits 0 when ATTR has the same derivation at both: every input of the build
# is the same. Exits non-zero otherwise, including when an evaluation fails, and
# when the change touches the CI workflow or this script, which no derivation
# records.
set -euo pipefail

usage="usage: unchanged.sh ATTR BASE_REF HEAD_REF [REPO_DIR]"
attr="${1:?$usage}"
repo="${4:-$(cd "$(dirname "$0")/../.." && pwd)}"
base="$(git -C "$repo" rev-parse --verify "${2:?$usage}^{commit}")"
head="$(git -C "$repo" rev-parse --verify "${3:?$usage}^{commit}")"

git -C "$repo" diff --quiet "$base" "$head" -- .github/workflows/ci.yml scripts/ci/unchanged.sh

drv() { nix eval --raw "git+file://$repo?rev=$1#$attr.drvPath"; }
# Plain assignments, so a failed evaluation stops the script (set -e) instead
# of comparing two empty strings.
before="$(drv "$base")"
after="$(drv "$head")"
[[ -n "$before" && "$before" == "$after" ]]
