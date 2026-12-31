#!/usr/bin/env bash
# Final gate before a pull request: the checks CI shares with this machine.
# Fixture builds, VM tests and the blast radius check are not run here;
# docs/ci.md gives their commands.
set -euo pipefail

"$(dirname "$0")/ci/checks.sh" static eval vexctl
echo "preflight: ok"
