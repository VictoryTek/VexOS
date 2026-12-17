# 0002. One build path

Status: accepted

## Context

vexos-nix built systems three ways: `mkHost` for the repo's outputs, `mkBaseModule` for exported modules, and six hand-written builders in the installed wrapper (`template/etc-nixos-flake.nix`). They drifted. Installed vanilla systems got GPU drivers the repo's vanilla builds did not load, and some builders passed `inputs` while others did not. The wrapper was copied once at install and never resynced, so `vexos-update`, `just fix-flake` and `scripts/upgrade-wrapper.sh` patched it in place with sed.

## Decision

The flake exports one function, `lib.mkVexosSystem`, and it is the only way a VexOS system is built. Its base is `inputs.nixpkgs`, on the NixOS release branch. Everything that builds a system calls it: the installed wrapper and CI. The VM tests call `vexosModules`, the module list `mkVexosSystem` is built from, with the same arguments, because the NixOS test driver takes modules rather than a finished system and sets the platform itself.

The installed wrapper (`/etc/nixos/flake.nix`) holds no logic. It calls `mkVexosSystem { hostDir = ./.; }`, which reads the machine's `hardware-configuration.nix`, its state file (ADR 0003) and an optional `local.nix` from that directory. CI passes fixtures directly as `{ hardware; state; }`. Its template ships in the repo, and CI evaluates that template exactly as shipped, pointed at the local checkout.

## Consequences

- The thing CI tests is the thing installed, so there is no second build path to drift.
- A wrapper with no logic needs no migrations. Format changes belong to the state file and its migrations, not to the wrapper.
- Changing the wrapper's shape is a breaking change for every installed host, so it stays as small as possible.

## Enforced by

`scripts/ci/check-template.sh`, in CI's eval job: it fails if `template/flake.nix` grows past 12 lines, contains logic (`let`, `if`, `import`, `builtins` and similar), or calls `mkVexosSystem` other than once; and it evaluates the template with every fixture and fails unless the result is the same derivation as the fixture's own system.
