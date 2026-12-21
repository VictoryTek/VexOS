#!/usr/bin/env bash
# Structural lints (docs/adr/0005-declarative-over-imperative.md,
# docs/adr/0006-one-choice-per-category.md,
# docs/adr/0011-layers-and-one-way-imports.md,
# docs/adr/0007-no-personal-data-and-sops-secrets.md,
# docs/adr/0018-installer.md,
# docs/adr/0010-decision-records-and-present-tense-docs.md).
#
#   scripts/ci/lint.sh [ROOT]
#
# ROOT defaults to the repository root. tests/lint/ holds trees that must fail.
set -euo pipefail

root="$(cd "${1:-$(dirname "$0")/../..}" && pwd)"
cap_file="$root/scripts/ci/mkforce-cap"
allow_file="$root/scripts/ci/allowlist.txt"
errors=0

fail() {
  echo "lint: $*" >&2
  errors=$((errors + 1))
}

mapfile -t files < <(
  cd "$root" && find . -name '*.nix' -not -path './tests/lint/*' -not -path './.git/*' | sed 's|^\./||' | sort
)

# 1. A profile imports core and its own files, never another profile.
for f in "${files[@]}"; do
  [[ "$f" == profiles/*/* ]] || continue
  own="${f#profiles/}"
  own="${own%%/*}"
  dir="$(dirname "$root/$f")"
  while read -r ref; do
    target="$(realpath -m --relative-to="$root" "$dir/$ref")"
    if [[ "$target" == profiles/* ]]; then
      other="${target#profiles/}"
      other="${other%%/*}"
      [[ "$other" == "$own" ]] || fail "$f references $ref (profile '$other'); profiles may import only core/ and their own files"
    fi
  done < <(grep -oE '(\.\.?/)+[A-Za-z0-9_./-]*' "$root/$f" || true)
done

# 2. A profile forces only options it owns (vexos.<profile>.*).
for f in "${files[@]}"; do
  [[ "$f" == profiles/*/* ]] || continue
  own="${f#profiles/}"
  own="${own%%/*}"
  while IFS=: read -r line text; do
    [[ "$text" == *"vexos.$own."* ]] || fail "$f:$line uses mkForce on an option profile '$own' does not own"
  done < <(grep -n 'mkForce' "$root/$f" || true)
done

# 3. mkForce stays at or under the recorded cap.
cap=0
[[ -f "$cap_file" ]] && cap="$(tr -d '[:space:]' <"$cap_file")"
count=0
for f in "${files[@]}"; do
  n="$(grep -o 'mkForce' "$root/$f" | wc -l || true)"
  count=$((count + n))
done
((count <= cap)) || fail "mkForce used $count times, cap is $cap (scripts/ci/mkforce-cap). Remove one, or raise the cap with a reason in the pull request."

# 4. Imperative steps only from the allowlist: "<path> <reason>" per line.
allowed=()
if [[ -f "$allow_file" ]]; then
  mapfile -t allowed < <(grep -vE '^\s*(#|$)' "$allow_file" | awk '{print $1}')
fi
for f in "${files[@]}"; do
  if grep -qE 'activationScripts|home\.activation|[Tt]ype = "oneshot"' "$root/$f"; then
    ok=0
    for a in "${allowed[@]}"; do [[ "$a" == "$f" ]] && ok=1; done
    ((ok)) || fail "$f has an activation script or one-shot service and is not in scripts/ci/allowlist.txt"
  fi
done

# 5. Every flake input and every role directory is named by a decision record
#    that is not superseded: `inputs.<name>` or `profiles/<name>/`, in backticks.
#    An argument of `outputs` other than `self` is an input too.
records=""
for r in "$root"/docs/adr/[0-9]*.md; do
  [[ -f "$r" ]] || continue
  grep -q '^Status: superseded' "$r" && continue
  records+="$(<"$r")"$'\n'
done
if [[ -f "$root/flake.nix" ]]; then
  inputs="$(nix eval --raw --option pure-eval true --expr "$(<"$root/flake.nix")" \
    --apply 'f: builtins.concatStringsSep "\n" (builtins.attrNames ((f.inputs or { })
      // removeAttrs (builtins.functionArgs (f.outputs or (_: { }))) [ "self" ]))')"
  while read -r name; do
    [[ -n "$name" ]] || continue
    grep -qF "\`inputs.$name\`" <<<"$records" ||
      fail "flake input '$name' is named by no decision record (add \`inputs.$name\` to one in docs/adr/)"
  done <<<"$inputs"
fi
if [[ -d "$root/profiles" ]]; then
  for d in "$root"/profiles/*/; do
    [[ -d "$d" ]] || continue
    name="$(basename "$d")"
    grep -qF "\`profiles/$name/\`" <<<"$records" ||
      fail "profiles/$name/ is named by no decision record (add \`profiles/$name/\` to one in docs/adr/)"
  done
fi

# 6. Secrets come from sops-nix, never from a plaintext path: no secret-file
#    option set to a literal path or string, and no /etc/nixos/secrets.
for f in "${files[@]}"; do
  while read -r line; do
    fail "$f:$line sets a secret-file option to a literal path; use config.sops.secrets.<name>.path"
  done < <(perl -0777 -ne '
    while (/(?:password|secret|token|key|credentials?|environment)Files?\s*=\s*\[?\s*(?:"(?!\$\{)|\.{0,2}\/)/gi) {
      print 1 + substr($_, 0, $-[0]) =~ tr/\n//, "\n";
    }' "$root/$f")
  while IFS=: read -r line _; do
    fail "$f:$line mentions /etc/nixos/secrets; use config.sops.secrets.<name>.path"
  done < <(grep -n '/etc/nixos/secrets' "$root/$f" || true)
done

# 7. Every role has a disk layout the installer applies
#    (docs/adr/0018-installer.md).
if [[ -d "$root/profiles" ]]; then
  for d in "$root"/profiles/*/; do
    [[ -d "$d" ]] || continue
    [[ -f "$d/disk-layout.nix" ]] ||
      fail "profiles/$(basename "$d")/ has no disk-layout.nix (the installer needs one per role)"
  done
fi

# 8. Comments describe the code as it is now: no history phrases
#    (docs/adr/0010-decision-records-and-present-tense-docs.md).
history='\b(previously|formerly|originally|used to (be|have|work|run|do|accept|set|use)|no longer|anymore|drift fix|renamed from|was (removed|renamed|replaced|moved|changed|added|dropped))\b'
mapfile -t sources < <(
  cd "$root" && find . \( -name '*.nix' -o -name '*.sh' -o -name '*.rs' \) \
    -not -path './tests/lint/*' -not -path './.git/*' -not -path '*/target/*' -not -path './result*' | sed 's|^\./||' | sort
)
for f in "${sources[@]}"; do
  while IFS=: read -r line text; do
    fail "$f:$line comment describes history ('$(grep -oiE "$history" <<<"$text" | head -1)'); history belongs in commit messages and decision records"
  done < <(grep -noE '(^|[[:space:]])(#|//[/!]?)[[:space:]].*' "$root/$f" | grep -iE "$history" || true)
done

if ((errors)); then
  echo "lint: $errors problem(s)" >&2
  exit 1
fi
echo "lint: ok (${#files[@]} files, mkForce $count/$cap)"
