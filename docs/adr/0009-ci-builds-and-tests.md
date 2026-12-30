# 0009. CI builds and tests, not only evaluates

Status: proposed

## Context

vexos-nix CI evaluated all 30 outputs and had one boot test (the GNOME desktop VM). Most of the 465 fix commits were runtime bugs: problems evaluation cannot see. Nothing tested the installer, the updater, the stateless boot or a server service.

## Decision

CI builds every system it evaluates. No hosted binary cache exists, so a machine compiles the in-house packages (`vexctl`) from source ([ADR 0015](0015-no-hosted-binary-cache.md)).

Each role has a VM test. A feature lands with a VM test that exercises it. The installer has an end-to-end VM test. An upgrade test installs the last release, updates it to the candidate, and checks that it boots and its services answer.

A pull request or push to `main` that changes only files under `docs/` or ending in `.md` skips the VM tests (`scripts/ci/docs-only.sh`). Release tags and manual runs always run them.

## Consequences

- Runtime breakage shows up in CI instead of on a machine.
- CI runs take longer, and a cache has to be set up and hosted.
- Writing a VM test is part of the cost of every new feature.

## Enforced by

Partly enforced. CI's build job builds every fixture system, its vexctl job builds and tests `vexctl`, and its vm-test job runs the VM tests. `tests/vm/installer.nix` runs the packaged `vexos-install` offline on a separate empty disk for each role, checks the files, accounts and state it wrote, and boots each disk. The server run also interrupts and resumes installation. `tests/vm/upgrade.nix` runs the last release (pinned in `tests/vm/previous-release.json`), migrates its state file with the candidate's `vexctl`, activates the candidate on it, and checks that sshd listens on port 22, root is locked and `vexctl` works. The binary cache settings are checked by ADR 0015's check. Not yet enforced: both upgrade systems use this checkout's nixpkgs, so a nixpkgs bump between releases is not covered; the upgrade test does not run `vexctl update`'s lookup of a release or install the last release (the last release has no installer), and does not reboot into the candidate; those parts rely on the `vexctl` tests and the desktop and installer boot tests. Also not enforced: a check that each feature lands with a test (review only for now).
