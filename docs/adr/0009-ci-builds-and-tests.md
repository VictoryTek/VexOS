# 0009. CI builds and tests, not only evaluates

Status: proposed

## Context

vexos-nix CI evaluated all 30 outputs and had one boot test (the GNOME desktop VM). Most of the 465 fix commits were runtime bugs: problems evaluation cannot see. Nothing tested the installer, the updater, the stateless boot or a server service.

## Decision

CI builds every system it evaluates. No hosted binary cache exists, so a machine compiles the in-house packages (`vexctl`) from source ([ADR 0015](0015-no-hosted-binary-cache.md)).

Each role has a VM test. A feature lands with a VM test that exercises it. The installer has an end-to-end VM test. An upgrade test installs the last release, updates it to the candidate, and checks that it boots and its services answer.

## Consequences

- Runtime breakage shows up in CI instead of on a machine.
- CI runs take longer, and a cache has to be set up and hosted.
- Writing a VM test is part of the cost of every new feature.

## Enforced by

Partly enforced. CI's build job builds every fixture system, its vexctl job builds and tests `vexctl`, and its vm-test job runs the desktop VM test. The binary cache settings are checked by ADR 0015's check. Not yet enforced: the installer and upgrade tests, which land with `vexctl` (step 4), and a check that each feature lands with a test (review only for now).
