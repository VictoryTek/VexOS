# 0002. One build path

Status: proposed

## Context

vexos-nix built systems three ways: `mkHost` for the repo's outputs, `mkBaseModule` for exported modules, and six hand-written builders in the installed wrapper (`template/etc-nixos-flake.nix`). They drifted. Installed vanilla systems got GPU drivers the repo's vanilla builds did not load, and some builders passed `inputs` while others did not. The wrapper was copied once at install and never resynced, so `vexos-update`, `just fix-flake` and `scripts/upgrade-wrapper.sh` patched it in place with sed.

## Decision

The flake exports one function, `lib.mkVexosSystem { hardware; settings; }`, and it is the only way a VexOS system is built. Everything that builds a system calls it: the installed wrapper, CI and the VM tests.

The installed wrapper (`/etc/nixos/flake.nix`) holds no logic. It imports the machine's `hardware-configuration.nix` and its state file (ADR 0003), and passes both to `mkVexosSystem`. Its template ships in the repo, and CI evaluates that template exactly as shipped, pointed at the local checkout.

## Consequences

- The thing CI tests is the thing installed, so there is no second build path to drift.
- A wrapper with no logic needs no migrations. Format changes belong to the state file and its migrations, not to the wrapper.
- Changing the wrapper's shape is a breaking change for every installed host, so it stays as small as possible.

## Enforced by

Not yet enforced. Both checks land with the skeleton (step 3): CI evaluates the shipped wrapper template against the checkout, and fails if the template grows beyond a fixed line count or contains anything except the call to `mkVexosSystem`.
