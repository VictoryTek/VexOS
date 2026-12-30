#!/usr/bin/env bash
# The checks CI and preflight share (docs/ci.md). A check added here runs in
# both.
#
#   scripts/ci/checks.sh GROUP...   static, eval or vexctl
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo"

run() {
  echo "== $*"
  "$@"
}

static() {
  local nix_files sh_files
  mapfile -t nix_files < <(git ls-files --cached --others --exclude-standard '*.nix')
  mapfile -t sh_files < <(git ls-files --cached --others --exclude-standard 'scripts/*.sh')
  run nix shell --inputs-from . nixpkgs#nixfmt -c nixfmt --check "${nix_files[@]}"
  run nix shell --inputs-from . nixpkgs#shellcheck -c shellcheck "${sh_files[@]}"
  run scripts/ci/lint.sh
  run scripts/ci/test-lints.sh
  run scripts/ci/check-ci-coverage.sh
  run scripts/ci/check-doc-refs.sh
  run scripts/ci/check-locales.sh
  run scripts/ci/check-reserved-users.sh
  run scripts/ci/check-schema.sh
  run scripts/ci/check-option-docs.sh
  run scripts/ci/check-fixtures.sh
  run scripts/ci/check-release.sh
  run scripts/ci/check-install.sh
  run scripts/ci/check-recipes.sh
}

# Each GPU display check fails at evaluation, so eval-systems.sh is its gate.
eval_group() {
  run scripts/ci/eval-systems.sh
  run nix build --no-link .#checks.x86_64-linux.craft-apps .#checks.x86_64-linux.brave-origin
  run scripts/ci/check-cache.sh
  run scripts/ci/check-template.sh
}

vexctl() {
  # CI has no other record of a failed build than this log.
  run nix build --no-link ${CI:+--print-build-logs} \
    .#checks.x86_64-linux.vexctl .#checks.x86_64-linux.vexctl-lint
}

(($#)) || {
  echo "usage: checks.sh static|eval|vexctl..." >&2
  exit 2
}
for group in "$@"; do
  case "$group" in
    static) static ;;
    eval) eval_group ;;
    vexctl) vexctl ;;
    *)
      echo "checks: unknown group '$group'" >&2
      exit 2
      ;;
  esac
done
