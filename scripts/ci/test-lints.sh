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

echo 'See [ADR 0019](0030-first.md).' >"$adr/reference.md"
expect_fail "doc-refs on an ambiguous citation" "ambiguous ADR 0019" \
  "$repo/scripts/ci/check-doc-refs.sh" "$adr/reference.md"

echo 'See [0019](0030-first.md).' >"$adr/reference.md"
expect_fail "doc-refs on a bare number link" "ambiguous ADR 0019" \
  "$repo/scripts/ci/check-doc-refs.sh" "$adr/reference.md"

for citation in 'ADRs 0019 and 0028' 'ADRs 0028 and 0019'; do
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

exit "$status"
