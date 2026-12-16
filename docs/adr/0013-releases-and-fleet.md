# 0013. Hosts follow releases; a private fleet repo tests real machines

Status: proposed

## Context

vexos-nix hosts followed `main`, and a daily workflow updated the lock file, so every machine took whatever landed each day. CI built stub hardware only, never the machines that actually run VexOS. Unused features stayed until someone noticed.

## Decision

Hosts follow release tags, not `main`. `main` can change freely; a release is cut when CI and the upgrade test (ADR 0009) pass.

A private fleet repository holds the owner's real machines' state files and hardware configurations. Its CI builds those exact systems against each release candidate. Hardware configurations never enter the VexOS repository.

Once a quarter, a prune pass removes options nothing uses, flake inputs past their reason and stale allowlist entries.

## Consequences

- A bad change on `main` does not reach machines until a release.
- Breakage on real hardware shows up in the fleet repo's CI before a machine updates.
- Releases are an extra step, and urgent fixes need a quick patch release.
- The fleet repo is private, so its results are not visible from VexOS pull requests.

## Enforced by

Not yet enforced. The release workflow and the wrapper's pin to a release tag land with `vexctl` (step 4). The fleet repo is created before the first machine cutover. The prune pass is a recurring task, with no check.
