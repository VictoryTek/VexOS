#!/usr/bin/env bash
# Stop hook: blocks Claude from finishing while the verify command fails.
input="$(cat)"

# Claude was already sent back once by this hook. Let it stop and report instead of looping.
if echo "$input" | grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true'; then
  exit 0
fi

cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0

# Nothing changed in the working tree (or not a git repo): nothing to verify.
[ -z "$(git status --porcelain 2>/dev/null)" ] && exit 0

# No flake yet (scaffold stage): nothing to evaluate.
[ -f flake.nix ] || exit 0

# The verify command cannot run on this machine: skip with a note instead of failing every turn.
if ! command -v nix >/dev/null 2>&1; then
  echo "skipping verify: nix not found; run Nix through WSL on Windows checkouts" >&2
  exit 0
fi

# Pure evaluation on purpose: no --impure. Untracked files are invisible to a
# git+file flake ref, so evaluate the working tree as a path.
output="$( { nix flake show "path:$PWD"; } 2>&1 )"
status=$?

if [ "$status" -ne 0 ]; then
  {
    echo "Verification failed (exit $status). Fix the failures, then re-run:"
    echo "  nix flake show path:\$PWD"
    echo "----"
    echo "$output" | tail -n 60
  } >&2
  exit 2
fi
exit 0
