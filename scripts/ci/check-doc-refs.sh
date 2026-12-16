#!/usr/bin/env bash
# Every relative Markdown link points at a file that exists
# (docs/adr/0010-decision-records-and-present-tense-docs.md).
#
#   scripts/ci/check-doc-refs.sh [FILE...]   defaults to AGENTS.md, README.md,
#                                            GLOSSARY.md and docs/**/*.md
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
if (($#)); then
  files=("$@")
else
  mapfile -t files < <(cd "$repo" && ls AGENTS.md README.md GLOSSARY.md 2>/dev/null; cd "$repo" && find docs -name '*.md' | sort)
  files=("${files[@]/#/$repo/}")
fi

missing=0
for f in "${files[@]}"; do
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
