#!/usr/bin/env bash
# Which roles did this change touch? (docs/adr/0012-blast-radius-check.md)
#
#   scripts/ci/blast-radius.sh BASE_REF
#
# Evaluates every fixture system at BASE_REF and at HEAD, and lists the
# fixtures whose system changed. Fails when every changed file sits in one
# profile but a fixture of another role changed. Writes a table to
# $GITHUB_STEP_SUMMARY when set.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
base="${1:?usage: blast-radius.sh BASE_REF}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"

if ! git -C "$repo" cat-file -e "$base:flake.nix" 2>/dev/null; then
  echo "blast-radius: $base has no flake.nix; nothing to compare"
  echo "Blast radius: base has no flake.nix, skipped." >>"$summary"
  exit 0
fi

work="$(mktemp -d)"
trap 'git -C "$repo" worktree remove --force "$work" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT
git -C "$repo" worktree add --detach "$work" "$base" >/dev/null

systems() { "$repo/scripts/ci/eval-systems.sh" "git+file://$1?rev=$(git -C "$1" rev-parse HEAD)" | awk '$2 != "-"'; }
# Plain assignments, so a failed evaluation stops the script (set -e) instead
# of leaving an empty table that would mark every fixture "new".
base_systems="$(systems "$work")"
head_systems="$(systems "$repo")"
declare -A before after role
while read -r name r drv; do before[$name]="$drv"; done <<<"$base_systems"
while read -r name r drv; do
  after[$name]="$drv"
  role[$name]="$r"
done <<<"$head_systems"

mapfile -t changed_files < <(git -C "$repo" diff --name-only "$base"...HEAD)
profiles_touched="$(printf '%s\n' "${changed_files[@]}" | awk -F/ '$1 == "profiles" {print $2}' | sort -u)"
only_profile=""
if [[ -n "$profiles_touched" && "$(wc -l <<<"$profiles_touched")" -eq 1 ]] &&
  ! printf '%s\n' "${changed_files[@]}" | grep -qv '^profiles/'; then
  only_profile="$profiles_touched"
fi

{
  echo "### Blast radius"
  echo
  echo "| Fixture | Role | System |"
  echo "|---|---|---|"
} >>"$summary"

status=0
for name in $(printf '%s\n' "${!after[@]}" | sort); do
  if [[ "${before[$name]:-}" == "${after[$name]}" ]]; then
    state="unchanged"
  elif [[ -z "${before[$name]:-}" ]]; then
    state="new"
  else
    state="changed"
    if [[ -n "$only_profile" && "${role[$name]}" != "$only_profile" ]]; then
      state="changed (outside profiles/$only_profile)"
      echo "blast-radius: change touches only profiles/$only_profile but changed $name (role ${role[$name]})" >&2
      status=1
    fi
  fi
  echo "blast-radius: $name (${role[$name]}): $state"
  echo "| $name | ${role[$name]} | $state |" >>"$summary"
done

exit "$status"
