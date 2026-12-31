#!/usr/bin/env bash
# CI and preflight cover the same checks (docs/ci.md): the workflow and
# preflight each run every group of scripts/ci/checks.sh, the workflow runs no
# other check script, and it builds every VM test the flake has, each of which
# docs/ci.md and AGENTS.md also name. Commented-out lines do not count.
#
#   scripts/ci/check-ci-coverage.sh [WORKFLOW DOC PREFLIGHT]
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
workflow="${1:-$repo/.github/workflows/ci.yml}"
doc="${2:-$repo/docs/ci.md}"
preflight="${3:-$repo/scripts/preflight.sh}"
status=0

fail() {
  echo "ci-coverage: $*" >&2
  status=1
}

# active FILE: its lines without the commented ones.
active() {
  grep -v '^[[:space:]]*#' "$1"
}

mapfile -t groups < <(sed -n 's/^    \([a-z]*\)) .*;;$/\1/p' "$repo/scripts/ci/checks.sh")
((${#groups[@]})) || fail "found no group in scripts/ci/checks.sh"
preflight_groups=" $(active "$preflight" | sed -n 's|.*ci/checks\.sh"\{0,1\} ||p' | tr '\n' ' ')"
for group in "${groups[@]}"; do
  grep -qE "run: scripts/ci/checks\.sh ([a-z]+ )*$group( |\$)" <<<"$(active "$workflow")" ||
    fail "$workflow does not run scripts/ci/checks.sh $group"
  [[ "$preflight_groups" == *" $group "* ]] ||
    fail "$preflight does not run group $group of scripts/ci/checks.sh"
done

# The two scripts that need the base of a pull request are CI's own.
while read -r script; do
  case "$script" in
    scripts/ci/checks.sh | scripts/ci/docs-only.sh | scripts/ci/blast-radius.sh) ;;
    *) fail "$workflow runs $script itself; add it to scripts/ci/checks.sh so preflight runs it too" ;;
  esac
done < <(active "$workflow" | grep -oE 'scripts/[A-Za-z0-9_./-]+\.sh' | sort -u)

names="$(nix eval --raw "$repo#checks.x86_64-linux" --apply \
  'cs: builtins.concatStringsSep "\n" (builtins.filter (n: builtins.substring 0 3 n == "vm-") (builtins.attrNames cs))')"
[[ -n "$names" ]] || fail "the flake has no vm- check"
for name in $names; do
  for file in "$workflow" "$doc" "$repo/AGENTS.md"; do
    grep -qE "checks\.x86_64-linux\.$name([^a-z0-9-]|\$)" <<<"$(active "$file")" ||
      fail "$file does not build .#checks.x86_64-linux.$name"
  done
done

((status == 0)) && echo "ci-coverage: ok"
exit "$status"
