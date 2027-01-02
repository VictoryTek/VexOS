#!/usr/bin/env bash
# The checks of CI and preflight (docs/ci.md). CI runs every group; preflight
# runs all but eval. Outside CI one run at a time holds a lock, so parallel
# sessions do not exhaust memory.
#
#   scripts/ci/checks.sh GROUP...   static, eval or vexctl
#   scripts/ci/checks.sh --list     the group names, one per line
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo"

groups=(static eval vexctl)

run() {
  echo "== $*"
  "$@"
}

group_static() {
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
group_eval() {
  run scripts/ci/eval-systems.sh
  run nix build --no-link .#checks.x86_64-linux.craft-apps .#checks.x86_64-linux.brave-origin \
    .#checks.x86_64-linux.t3code .#checks.x86_64-linux.chatgpt-desktop .#checks.x86_64-linux.craft-clis
  run scripts/ci/check-cache.sh
  run scripts/ci/check-template.sh
}

group_vexctl() {
  # CI has no other record of a failed build than this log.
  run nix build --no-link ${CI:+--print-build-logs} \
    .#checks.x86_64-linux.vexctl .#checks.x86_64-linux.vexctl-lint
}

(($#)) || {
  echo "usage: checks.sh GROUP..." >&2
  exit 2
}
if [[ "$1" == --list ]]; then
  printf '%s\n' "${groups[@]}"
  exit 0
fi
if [[ -z "${CI:-}" ]]; then
  lock="${XDG_CACHE_HOME:-$HOME/.cache}/vexos-checks.lock"
  mkdir -p "${lock%/*}"
  exec 9>>"$lock"
  flock -n 9 || {
    echo "checks: waiting for another run to finish"
    flock 9
  }
fi
for group in "$@"; do
  [[ " ${groups[*]} " == *" $group "* ]] || {
    echo "checks: unknown group '$group'" >&2
    exit 2
  }
  "group_$group"
done
