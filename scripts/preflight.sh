#!/usr/bin/env bash
# Final gate before a pull request: the checks light enough for this machine.
# CI runs the rest (evaluating every system, fixture builds, VM tests and the
# blast radius check); docs/ci.md gives their commands.
set -euo pipefail

"$(dirname "$0")/ci/checks.sh" static vexctl
echo "preflight: ok"
