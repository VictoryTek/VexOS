# 0009. CI builds and tests, not only evaluates

Status: proposed

## Context

vexos-nix CI evaluated all 30 outputs and had one boot test (the GNOME desktop VM). Most of the 465 fix commits were runtime bugs: problems evaluation cannot see. Nothing tested the installer, the updater, the stateless boot or a server service.

## Decision

CI builds every system it evaluates, and pushes the results to a binary cache so no machine compiles the in-house packages. No cache exists today. Which one CI pushes to (self-hosted Harmonia, or a hosted service such as Cachix or garnix) is decided in the skeleton step, before the build job lands.

Each role has a VM test. A feature lands with a VM test that exercises it. The installer has an end-to-end VM test. An upgrade test installs the last release, updates it to the candidate, and checks that it boots and its services answer.

## Consequences

- Runtime breakage shows up in CI instead of on a machine.
- CI runs take longer, and a cache has to be set up and paid for in storage or hosting.
- Writing a VM test is part of the cost of every new feature.

## Enforced by

Partly enforced. CI's vm-test job builds the desktop system and runs its VM test. No binary cache yet (deferred to step 4). Not yet enforced: the installer and upgrade tests, which land with `vexctl` (step 4), and a check that each feature lands with a test (review only for now).
