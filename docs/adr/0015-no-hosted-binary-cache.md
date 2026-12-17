# 0015. No hosted binary cache until Harmonia

Status: accepted

## Context

[ADR 0014](0014-garnix-binary-cache.md) chose garnix as the binary cache. garnix has shut down and deleted its data, and its cache hosts no longer resolve. The other free hosted option, Cachix, publishes its free limit as "5 GB of storage for open source projects" without saying whether that is per cache or per account, and every hosted service is a third party every host would trust. A self-hosted Harmonia is the goal but is not set up.

## Decision

Systems use only the official NixOS cache (`cache.nixos.org`). No hosted cache for in-house packages exists: a machine that installs `vexctl` compiles it from source. A self-hosted Harmonia gets its own record when it exists, and adds its substituter and key in `core/nix.nix`.

## Consequences

- No third-party service or signing key is trusted, and no cache can disappear under the system.
- Installs and updates that include in-house packages build them locally, which is slower. `vexctl` is small; larger in-house packages (Electron apps) will make this cost real, which brings Harmonia forward.

## Enforced by

`scripts/ci/check-cache.sh` (CI eval job, preflight) fails when a fixture system's substituters or trusted keys are not exactly those of `cache.nixos.org`.
