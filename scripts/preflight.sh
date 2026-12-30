#!/usr/bin/env bash
# Final gate before a pull request: everything CI checks except the VM test.
# Run the VM tests separately: nix build .#checks.x86_64-linux.vm-{desktop,secrets,installer,upgrade}
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"

run() {
  echo "== $*"
  "$@"
}

mapfile -t nix_files < <(git ls-files --cached --others --exclude-standard '*.nix')
mapfile -t sh_files < <(git ls-files --cached --others --exclude-standard "scripts/*.sh")

run nix shell --inputs-from . nixpkgs#nixfmt -c nixfmt --check "${nix_files[@]}"
run nix shell --inputs-from . nixpkgs#shellcheck -c shellcheck "${sh_files[@]}"
run scripts/ci/lint.sh
run scripts/ci/test-lints.sh
run scripts/ci/check-doc-refs.sh
run scripts/ci/check-locales.sh
run scripts/ci/check-reserved-users.sh
run scripts/ci/check-schema.sh
run scripts/ci/check-option-docs.sh
run scripts/ci/check-fixtures.sh
run scripts/ci/check-release.sh
run scripts/ci/check-install.sh
run scripts/ci/check-recipes.sh
run scripts/ci/eval-systems.sh
run nix build --no-link .#checks.x86_64-linux.craft-apps .#checks.x86_64-linux.brave-origin
run scripts/ci/check-cache.sh
run scripts/ci/check-template.sh
run nix build --no-link .#checks.x86_64-linux.vexctl .#checks.x86_64-linux.vexctl-lint
echo "preflight: ok"
