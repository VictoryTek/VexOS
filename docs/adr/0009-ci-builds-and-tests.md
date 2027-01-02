# 0009. CI builds and tests, not only evaluates

Status: proposed

## Context

vexos-nix CI evaluated all 30 outputs and had one boot test (the GNOME desktop VM). Most of the 465 fix commits were runtime bugs: problems evaluation cannot see. Nothing tested the installer, the updater, the stateless boot or a server service.

## Decision

CI builds every system it evaluates. CI and preflight run one check script, preflight without the memory-heavy `eval` group, and the CI-only gates are listed in [docs/ci.md](../ci.md). No hosted binary cache exists, so a machine compiles the in-house packages (`vexctl`) from source ([ADR 0015](0015-no-hosted-binary-cache.md)).

Each role has a VM test. A feature lands with a VM test that exercises it. The installer has an end-to-end VM test. An upgrade test installs the last release, updates it to the candidate, and checks that it boots and its services answer.

A pull request that changes only files under `docs/` or ending in `.md` skips the VM tests (`scripts/ci/docs-only.sh`). Release tags and manual runs always run them.

A pull request skips a fixture build or VM test whose derivation equals the base branch's (`scripts/ci/unchanged.sh`): the base's own pull request, or the nightly run, already built it.

A push to `main` skips the fixture builds and VM tests, which its pull request ran; a nightly run does them all on `main`. So a break that only appears once two pull requests meet shows up within a day, not at once.

## Consequences

- Runtime breakage shows up in CI instead of on a machine.
- CI runs take longer, and a cache has to be set up and hosted.
- Writing a VM test is part of the cost of every new feature.

## Enforced by

Partly enforced. `scripts/ci/check-ci-coverage.sh` keeps the workflow, preflight and the documented VM command in step (not the events each job runs on). CI's build job builds every fixture system, its vexctl job builds and tests `vexctl`, and its vm-test job runs the VM tests. `tests/vm/installer.nix` runs the packaged `vexos-install` offline on a separate empty disk for each role, checks the files, accounts and state it wrote, and boots each disk. The server run also interrupts and resumes installation. The upgrade tests start from the last release (pinned in `tests/vm/previous-release.json`, which `scripts/ci/check-release.sh` keeps current). `tests/vm/upgrade.nix`, the path for a release without an updater, migrates its state file with the candidate's `vexctl`, activates the candidate on it, and checks that sshd listens on port 22, root is locked and `vexctl` works. `tests/vm/update.nix` installs the last release on a disk, runs `vexctl update` against releases served from directories, boots the candidate, rolls back and boots the last release again. Not yet enforced: both use this checkout's inputs for the last release, so a nixpkgs bump between releases is not covered; the lookup on GitHub and the download of inputs are left to the `vexctl` tests; a state format change is exercised end to end only while the last release reads an older one. Also not enforced: a check that each feature lands with a test (review only for now).
