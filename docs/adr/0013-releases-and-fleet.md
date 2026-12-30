# 0013. Hosts follow releases; a private fleet repo tests real machines

Status: proposed

## Context

vexos-nix hosts followed `main`, and a daily workflow updated the lock file, so every machine took whatever landed each day. CI built stub hardware only, never the machines that actually run VexOS. Unused features stayed until someone noticed.

## Decision

Hosts follow releases, not `main`. `main` can change freely. A release is a published GitHub release of a tag `vN.N.N`, made only after CI, the upgrade test (ADR 0009) included, passed on the tagged commit. That publication is the one boundary: the installer (ADR 0018) and `vexctl update` (ADR 0016) pick the highest version among published releases that are neither draft nor prerelease, never a bare tag. Publishing and recovery: [docs/releasing.md](../releasing.md).

A private fleet repository holds the owner's real machines' state files and hardware configurations. Its CI builds those exact systems against each release candidate. Hardware configurations never enter the VexOS repository.

Once a quarter, a prune pass removes options nothing uses, flake inputs past their reason and stale allowlist entries.

## Consequences

- A bad change on `main` does not reach machines until a release.
- Breakage on real hardware shows up in the fleet repo's CI before a machine updates.
- Releases are an extra step, and urgent fixes need a quick patch release.
- The fleet repo is private, so its results are not visible from VexOS pull requests.

## Enforced by

Partly enforced. `scripts/ci/check-release.sh` checks that the wrapper template pins `vexos` to the tag of the version in `vexctl/Cargo.toml`, and that a pushed tag equals that tag. `.github/workflows/release.yml` runs it on every `v*` tag, runs the full CI on the tagged commit, and publishes a GitHub release only when both pass. `scripts/release.sh` sets the version and the pin together. `scripts/ci/check-install.sh` and the `vexctl` tests check that only published releases are picked. The upgrade test (ADR 0009, `tests/vm/upgrade.nix`) runs in CI; `scripts/release.sh` reminds the releaser to point `tests/vm/previous-release.json` at the new tag after tagging, which no check enforces. Not yet enforced: the fleet repo (created before the first machine cutover) and the prune pass (a recurring task, with no check).
