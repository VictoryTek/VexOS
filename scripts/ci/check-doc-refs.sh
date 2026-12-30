#!/usr/bin/env bash
# Check relative Markdown links and the decision record index
# (docs/adr/0010-decision-records-and-present-tense-docs.md).
#
#   scripts/ci/check-doc-refs.sh [FILE...]   defaults to AGENTS.md, README.md,
#                                            GLOSSARY.md and docs/**/*.md
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
if (($#)); then
  files=("$@")
else
  if [[ ! -f "$repo/docs/adr/README.md" ]]; then
    echo "doc-refs: missing docs/adr/README.md" >&2
    exit 1
  fi
  mapfile -t files < <(cd "$repo" && ls AGENTS.md README.md GLOSSARY.md 2>/dev/null; cd "$repo" && find docs -name '*.md' | sort)
  files=("${files[@]/#/$repo/}")
fi

# Count index entries only. Links in the introduction or template do not count.
check_index() {
  local index="$1" entries file name id entry
  local -A seen=([0019]=1)
  entries="$(sed -n '/^## Index$/,/^## /p' "$index" | grep '^- \[' || true)"
  for file in "${index%/*}"/[0-9]*.md; do
    [[ -f "$file" ]] || continue
    name="${file##*/}"
    id="${name%%-*}"
    # Only these two historical filenames share a number.
    case "$name" in
      0019-boot-loader.md|0019-gpu-modules.md) id="${name%.md}" ;;
    esac
    if [[ -v "seen[$id]" ]]; then
      echo "doc-refs: duplicate ADR number $id in $name" >&2
      missing=$((missing + 1))
    fi
    seen[$id]=1
    entry="$(grep -F "]($name)" <<<"$entries" || true)"
    if [[ -z "$entry" || "$entry" == *$'\n'* ]]; then
      echo "doc-refs: $name must appear once in $index" >&2
      missing=$((missing + 1))
    elif [[ "$entry" != "- [$id. "* ]]; then
      echo "doc-refs: expected $id for $name in $index" >&2
      missing=$((missing + 1))
    fi
  done
}

missing=0
for f in "${files[@]}"; do
  if [[ "$f" == */adr/README.md || "$f" == adr/README.md ]]; then
    check_index "$f"
  fi
  if grep -nE '((^|[^[:alnum:]])ADRs?[ -]([0-9]{4}(, | and ))*|\[)0019([^[:alnum:]-]|$)' "$f" >&2; then
    echo "doc-refs: $f has an ambiguous ADR 0019, use the full filename stem" >&2
    missing=$((missing + 1))
  fi
  # Match the visible ID to the filename, including links outside docs/adr/.
  while read -r link; do
    id="${link%%]*}"
    id="${id##* }"
    target="${link#*](}"
    target="${target%%#*}"
    if [[ "${target##*/}" != "$id.md" ]]; then
      echo "doc-refs: $f label $id does not match $target" >&2
      missing=$((missing + 1))
    fi
  done < <(grep -oE '\[ADR 0019-[a-z-]+\]\([^) ]+' "$f")
  dir="$(dirname "$f")"
  # Inline links outside code spans: ](target) or ](target#anchor)
  # shellcheck disable=SC2016 # backticks are literal: they strip code spans
  while read -r target; do
    target="${target%%#*}"
    [[ -z "$target" || "$target" =~ ^[a-z]+: ]] && continue
    if [[ ! -e "$dir/$target" ]]; then
      echo "doc-refs: $f links to $target, which does not exist" >&2
      missing=$((missing + 1))
    fi
  done < <(sed 's/`[^`]*`//g' "$f" | grep -oE '\]\([^) ]+\)' | sed -E 's/^\]\((.*)\)$/\1/')
done

((missing == 0)) || exit 1
echo "doc-refs: ok (${#files[@]} files)"
