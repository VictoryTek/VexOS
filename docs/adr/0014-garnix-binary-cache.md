# 0014. garnix is the binary cache

Status: superseded by 0015

## Context

[ADR 0009](0009-ci-builds-and-tests.md) needs a binary cache so no machine compiles the in-house packages, starting with `vexctl`. A self-hosted Harmonia is the eventual goal but is not set up. The repository is public. garnix's free plan includes 1,500 build minutes a month and a public cache that needs no token; Cachix's free plan gives 5 GB for open source projects but needs an account token in CI.

## Decision

garnix builds `packages.x86_64-linux.*` (`garnix.yaml`) and serves the cache at `https://cache.garnix.io`. Every VexOS system lists that substituter and its public key in `core/nix.nix`. GitHub CI keeps building the fixtures and running the VM tests, so garnix's build minutes cover only in-house packages. A self-hosted Harmonia replaces garnix by changing the two settings in `core/nix.nix`, in a new record that supersedes this one.

## Consequences

- Machines download `vexctl` instead of compiling it; no token or signing key is managed.
- The cache depends on a third party and its free tier; every host trusts garnix's signing key.
- A new in-house package goes under `packages` and is cached with no further setup.

## Enforced by

`scripts/ci/check-cache.sh` (CI eval job) fails when a fixture system lacks the substituter or key. garnix reports its own build status as a GitHub check on pull requests.
