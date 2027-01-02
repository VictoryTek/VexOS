#!/usr/bin/env bash
# Each lint must reject the broken trees in tests/lint/, for the reason the
# tree was built to show; a lint that passes everything enforces nothing.
# Systems that break an evaluation-time rule must also fail to evaluate.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
status=0

# expect_fail WHAT PATTERN CMD...: CMD must fail and print PATTERN.
expect_fail() {
  local what="$1" pattern="$2" out
  shift 2
  if out="$("$@" 2>&1)"; then
    echo "test-lints: $what passed but must fail" >&2
    status=1
  elif ! grep -qF -- "$pattern" <<<"$out"; then
    echo "test-lints: $what failed, but not with '$pattern':" >&2
    echo "$out" >&2
    status=1
  else
    echo "test-lints: $what rejected, as expected"
  fi
}

lint_case() {
  expect_fail "lint on tests/lint/$1" "$2" "$repo/scripts/ci/lint.sh" "$repo/tests/lint/$1"
}

lint_case cross-import "profiles may import only core/"
lint_case cross-force "uses mkForce on an option"
lint_case force-cap "scripts/ci/mkforce-cap"
lint_case activation "is not in scripts/ci/allowlist.txt"
lint_case unrecorded-input "flake input 'unrecorded' is named by no decision record"
lint_case implicit-input "flake input 'implicit' is named by no decision record"
lint_case unrecorded-profile "profiles/unrecorded/ is named by no decision record"
lint_case superseded-profile "profiles/superseded/ is named by no decision record"
lint_case layout-missing "profiles/nolayout/ has no disk-layout.nix"
lint_case history-comment "comment describes history"
lint_case plaintext-secret-dir "mentions /etc/nixos/secrets"
lint_case plaintext-secret-path "sets a secret-file option to a literal path"
if "$repo/scripts/ci/lint.sh" "$repo/tests/lint/sops-secret-ok" >/dev/null 2>&1; then
  echo "test-lints: lint accepted tests/lint/sops-secret-ok, as expected"
else
  echo "test-lints: lint on tests/lint/sops-secret-ok failed but must pass" >&2
  status=1
fi
expect_fail "template lint on tests/lint/template-logic.nix" "contains logic" \
  "$repo/scripts/ci/check-template.sh" lint "$repo/tests/lint/template-logic.nix"
expect_fail "release check on tests/lint/template-unpinned.nix" "it must be github:VictoryTek/VexOS/v" \
  "$repo/scripts/ci/check-release.sh" "$repo/tests/lint/template-unpinned.nix"
expect_fail "release check on tests/lint/template-wrong-tag.nix" "it must be github:VictoryTek/VexOS/v" \
  "$repo/scripts/ci/check-release.sh" "$repo/tests/lint/template-wrong-tag.nix"
expect_fail "release check on a wrong tag" "is not v" \
  "$repo/scripts/ci/check-release.sh" --tag v9.9.9
expect_fail "release check on a stale upgrade pin" "but the last release is" \
  "$repo/scripts/ci/check-release.sh" --previous "$repo/tests/lint/previous-release-stale.json" 0.1.1
expect_fail "release check on an upgrade pin with a wrong rev" "which is not the commit of" \
  "$repo/scripts/ci/check-release.sh" --previous "$repo/tests/lint/previous-release-wrong-rev.json" 0.1.1
expect_fail "fixture check on tests/lint/fixtures-missing" "no fixture in tests/lint/fixtures-missing/fixtures sets role = server" \
  "$repo/scripts/ci/check-fixtures.sh" "$repo/tests/lint/fixtures-missing/schema.json" "$repo/tests/lint/fixtures-missing/fixtures"
expect_fail "fixture check on a schema without an enum" "has no enum for 'role'" \
  "$repo/scripts/ci/check-fixtures.sh" "$repo/tests/lint/fixtures-no-enum.json" "$repo/tests/lint/fixtures-missing/fixtures"
expect_fail "option docs check on tests/lint/options-stale.md" "is out of date" \
  "$repo/scripts/ci/check-option-docs.sh" "$repo/tests/lint/options-stale.md"
expect_fail "doc-refs on tests/lint/broken-link.md" "which does not exist" \
  "$repo/scripts/ci/check-doc-refs.sh" "$repo/tests/lint/broken-link.md"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
adr="$scratch/adr"
mkdir "$adr"
touch "$adr/0030-first.md"
echo '## Index' >"$adr/README.md"
expect_fail "doc-refs on an unindexed ADR" "0030-first.md must appear once" \
  "$repo/scripts/ci/check-doc-refs.sh" "$adr/README.md"

for citation in '[ADR 0019](0030-first.md)' '[0019](0030-first.md)' \
  'ADRs 0019 and 0028' 'ADRs 0028 and 0019'; do
  echo "See $citation." >"$adr/reference.md"
  expect_fail "doc-refs on $citation" "ambiguous ADR 0019" \
    "$repo/scripts/ci/check-doc-refs.sh" "$adr/reference.md"
done

touch "$adr/0019-boot-loader.md"
echo 'See [ADR 0019-gpu-modules](0019-boot-loader.md).' >"$adr/reference.md"
expect_fail "doc-refs on a misdirected ADR link" "does not match" \
  "$repo/scripts/ci/check-doc-refs.sh" "$adr/reference.md"

echo '- [0030. First](0030-first.md)' >>"$adr/README.md"
echo '- [0019. Boot](0019-boot-loader.md)' >>"$adr/README.md"
expect_fail "doc-refs on an ambiguous index entry" "expected 0019-boot-loader" \
  "$repo/scripts/ci/check-doc-refs.sh" "$adr/README.md"

printf '%s\n' '## Index' '- [0019-boot-loader. Boot](0019-boot-loader.md)' >"$adr/README.md"
touch "$adr/0030-second.md"
printf '%s\n' '- [0030. First](0030-first.md)' '- [0030. Second](0030-second.md)' >>"$adr/README.md"
expect_fail "doc-refs on a new ADR number collision" "duplicate ADR number 0030" \
  "$repo/scripts/ci/check-doc-refs.sh" "$adr/README.md"

expect_fail "recipe check on a removed and a renamed-parameter recipe" "'rollback' from the last release is missing" \
  "$repo/scripts/ci/check-recipes.sh" "$repo/tests/lint/recipes-old.just" "$repo/tests/lint/recipes-removed.just"
expect_fail "recipe check on a renamed parameter" "'ssh target' from the last release" \
  "$repo/scripts/ci/check-recipes.sh" "$repo/tests/lint/recipes-old.just" "$repo/tests/lint/recipes-removed.just"
if "$repo/scripts/ci/check-recipes.sh" "$repo/tests/lint/recipes-old.just" "$repo/tests/lint/recipes-added.just" >/dev/null 2>&1; then
  echo "test-lints: recipe check accepted an added recipe, as expected"
else
  echo "test-lints: recipe check on tests/lint/recipes-added.just failed but must pass" >&2
  status=1
fi

# CI and preflight run scripts/ci/checks.sh, and every VM test is both run by
# CI and documented. Each broken copy of the real files must be rejected.
coverage_case() {
  local what="$1" pattern="$2" workflow="$3" doc="$4" preflight="${5:-$repo/scripts/preflight.sh}"
  expect_fail "CI coverage check on $what" "$pattern" \
    "$repo/scripts/ci/check-ci-coverage.sh" "$workflow" "$doc" "$preflight"
}
ci="$repo/.github/workflows/ci.yml"
ci_doc="$repo/docs/ci.md"
sed '/checks\.x86_64-linux\.vm-htpc/d' "$ci" >"$scratch/ci-no-vm.yml"
coverage_case "a workflow missing a VM test" "vm-htpc" "$scratch/ci-no-vm.yml" "$ci_doc"
sed '/checks\.x86_64-linux\.vm-installer\.entries\.htpc/d' "$ci" >"$scratch/ci-no-part.yml"
coverage_case "a workflow missing one part of a VM test" "vm-installer.entries.htpc" "$scratch/ci-no-part.yml" "$ci_doc"
sed 's/checks\.x86_64-linux\.vm-server//' "$ci_doc" >"$scratch/no-vm.md"
coverage_case "a document missing a VM test" "vm-server" "$ci" "$scratch/no-vm.md"
{
  cat "$ci"
  echo '        run: scripts/ci/lint.sh'
} >"$scratch/ci-direct.yml"
coverage_case "a workflow running a check of its own" "scripts/ci/lint.sh" "$scratch/ci-direct.yml" "$ci_doc"
sed '/checks\.sh eval/d' "$ci" >"$scratch/ci-no-group.yml"
coverage_case "a workflow missing a check group" "checks.sh eval" "$scratch/ci-no-group.yml" "$ci_doc"
sed 's/^\( *\)\(run: .*checks\.sh eval\)/\1# \2/' "$ci" >"$scratch/ci-off-group.yml"
coverage_case "a commented-out check group" "checks.sh eval" "$scratch/ci-off-group.yml" "$ci_doc"
sed 's/^\( *\)\(- checks\.x86_64-linux\.vm-htpc\)/\1# \2/' "$ci" >"$scratch/ci-off-vm.yml"
coverage_case "a commented-out VM test" "vm-htpc" "$scratch/ci-off-vm.yml" "$ci_doc"
sed 's/ static vexctl$/ vexctl/' "$repo/scripts/preflight.sh" >"$scratch/preflight.sh"
coverage_case "a preflight missing a check group" "group static" "$ci" "$ci_doc" "$scratch/preflight.sh"
sed 's/ vexctl$/ # vexctl/' "$repo/scripts/preflight.sh" >"$scratch/preflight-inline.sh"
coverage_case "a group named only in a comment" "group vexctl" "$ci" "$ci_doc" "$scratch/preflight-inline.sh"
sed 's/- checks\.x86_64-linux\.vm-htpc/- other # checks.x86_64-linux.vm-htpc/' "$ci" >"$scratch/ci-inline.yml"
coverage_case "a VM test named only in a comment" "vm-htpc" "$scratch/ci-inline.yml" "$ci_doc"

# A system that enables Docker or a non-Podman OCI backend must not evaluate
# (docs/adr/0001-podman-only-container-runtime.md).
runtime_case() {
  local module="$1" pattern="$2"
  expect_fail "evaluation with $module" "$pattern" \
    nix eval "$repo#nixosConfigurations.desktop-qemu.extendModules" --apply \
    "e: (e { modules = [ { $module } ]; }).config.system.build.toplevel.drvPath"
}
runtime_case "virtualisation.docker.enable = true;" "virtualisation.docker.enable is set"
runtime_case "virtualisation.docker.rootless.enable = true;" "virtualisation.docker.rootless.enable is set"
runtime_case 'virtualisation.oci-containers.backend = "docker";' 'virtualisation.oci-containers.backend is "docker"'

# CI skips the VM tests when docs-only.sh accepts a change, so it must reject
# everything else.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
docs_git() { git -C "$work" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
docs_git init -q
mkdir "$work/docs" "$work/core"
echo code >"$work/core/a.nix"
docs_git add -A
docs_git commit -qm base
# docs_case WHAT WANT BASE [HEAD]: docs-only.sh must give WANT (skip or run).
docs_case() {
  local got=run
  if "$repo/scripts/ci/docs-only.sh" "$3" "${4:-HEAD}" "$work" >/dev/null 2>&1; then got=skip; fi
  if [[ $got == "$2" ]]; then
    echo "test-lints: docs-only on $1 says $2, as expected"
  else
    echo "test-lints: docs-only on $1 says $got but must say $2" >&2
    status=1
  fi
}
docs_commit() {
  docs_git add -A
  docs_git commit -qm "$1"
}
docs_case "an empty change" run HEAD
echo text >"$work/docs/a.json"
echo text >"$work/README.md"
docs_commit docs
docs_case "docs/ and .md files" skip HEAD~1
docs_case "an unknown base" run 0000000000000000000000000000000000000000
echo more >>"$work/README.md"
echo more >>"$work/core/a.nix"
docs_commit mixed
docs_case "docs and code" run HEAD~1
docs_git mv core/a.nix docs/a.nix
docs_commit move
docs_case "code moved into docs/" run HEAD~1
# CI checks out a pull request merged into its base. A code edit the base also
# made is missing from that merge, so the head is what gets compared.
docs_git switch -qc pr
echo same >>"$work/docs/a.nix"
mv "$work/docs/a.nix" "$work/core/a.nix"
echo pr >>"$work/README.md"
docs_commit pr
docs_git switch -q -
docs_git checkout -q pr -- core
docs_git rm -q --ignore-unmatch docs/a.nix
docs_commit "same code edit on the base"
docs_git switch -qc merged
docs_git merge -q --no-edit pr
docs_case "code the base also changed" run "$(docs_git rev-parse HEAD^1)" pr

# CI skips a build or VM test when unchanged.sh accepts it, so it must reject
# everything that could change the result.
same="$work/same"
mkdir -p "$same/.github/workflows"
same_git() { git -C "$same" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
same_git init -q
cat >"$same/flake.nix" <<'FLAKE'
{
  outputs = _: {
    x = derivation {
      name = "x";
      system = "x86_64-linux";
      builder = "/bin/sh";
      input = builtins.readFile ./code;
    };
  };
}
FLAKE
# same_case WHAT WANT FILE [ATTR]: commits a change to FILE; unchanged.sh must
# then give WANT (skip or run).
same_case() {
  local got=run
  echo "$1" >>"$same/$3"
  same_git add -A
  same_git commit -qm "$1"
  if "$repo/scripts/ci/unchanged.sh" "${4:-x}" HEAD^1 HEAD "$same" >/dev/null 2>&1; then got=skip; fi
  if [[ $got == "$2" ]]; then
    echo "test-lints: unchanged on $1 says $2, as expected"
  else
    echo "test-lints: unchanged on $1 says $got but must say $2" >&2
    status=1
  fi
}
echo one >"$same/code"
same_git add -A
same_git commit -qm base
same_case "a file the build does not read" skip notes.md
same_case "a file the build reads" run code
same_case "an attribute that does not evaluate" run notes.md missing
same_case "the CI workflow" run .github/workflows/ci.yml

exit "$status"
