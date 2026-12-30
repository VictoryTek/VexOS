#!/usr/bin/env bash
# The bootstrap installer runs the newest published stable release, and nothing
# when it cannot tell which that is (docs/adr/0018-installer.md). It runs
# scripts/install.sh with a `curl` that serves release lists from disk and a
# `nix` that prints the installer it was asked to run.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

real_nix="$(command -v nix)"
cat >"$work/nix" <<STUB
#!/usr/bin/env bash
if [[ " \$* " == *" run "* ]]; then
  echo "ran \$*"
else
  exec "$real_nix" "\$@"
fi
STUB
real_curl="$(command -v curl)"
cat >"$work/curl" <<STUB
#!/usr/bin/env bash
exec "$real_curl" "\${@:1:\$#-1}" "file://$work/releases.json"
STUB
chmod +x "$work/nix" "$work/curl"

release() { # tag draft prerelease
  printf '{"tag_name":"%s","draft":%s,"prerelease":%s}' "$1" "$2" "$3"
}

bootstrap() {
  PATH="$work:$PATH" bash "$repo/scripts/install.sh" 2>&1
}

picks() { # expected-tag release-list
  echo "$2" >"$work/releases.json"
  out="$(bootstrap)" && [[ "$out" == *"github:VictoryTek/VexOS/$1#installer"* ]] || {
    echo "check-install: wanted $1 from $2, got: $out" >&2
    exit 1
  }
}

refuses() { # why
  if out="$(bootstrap)" || [[ "$out" == *"ran "* ]]; then
    echo "check-install: ran an installer with $1: $out" >&2
    exit 1
  fi
}

picks v0.10.0 "[$(release v0.9.0 false false),$(release v0.10.0 false false),
  $(release v0.12.0 true false),$(release v0.11.0 false true),$(release v1.0.0-rc1 false false)]"

echo "[]" >"$work/releases.json"
refuses "no release"
echo "[$(release v0.2.0 true false)]" >"$work/releases.json"
refuses "no eligible release"
echo '{"message":"API rate limit exceeded"}' >"$work/releases.json"
refuses "an error body"
rm "$work/releases.json"
refuses "an unreachable release list"

echo "check-install: the installer follows published releases only"
