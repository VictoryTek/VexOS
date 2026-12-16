# 0011. Layers with one-way imports

Status: accepted

## Context

In vexos-nix, changes for one role kept reaching others through the module wiring. `zfs-server.nix` made the display manager wait for ZFS; `gpu/vm.nix` force-disabled Steam, OpenRazer and ZFS; `gaming.nix` set a GNOME option, so vanilla declared a stub option to satisfy it. Shared modules gained settings only one role wanted. Splitting roles into separate repositories was considered and rejected: the shared base would be copied or pinned at different versions per repo, and the drift would move to where no single CI run could see it.

## Decision

All roles stay in one repository, in layers:

- `core/`: used by every role. It declares every option (ADR 0004).
- `profiles/<role>/`: one directory per role. A profile imports `core/` and its own files only, never another profile.
- Feature modules: optional, each importing only `core/`.

A profile sets options under its own namespace, plus core options at `lib.mkDefault` priority. A profile never uses `lib.mkForce` on an option it does not own.

Each feature module, and each profile, evaluates alone with `core/`.

## Consequences

- A change for one role cannot reach another except through `core/`, where it is visible.
- Hidden coupling, like the vanilla stub option, fails evaluation instead of hiding.
- Some code that two roles share has to move into `core/` or a feature module, rather than being imported across profiles.

## Enforced by

`scripts/ci/lint.sh` (CI static job) fails when a profile references a path in another profile, or uses `mkForce` on an option outside `vexos.<role>.*`; `scripts/ci/test-lints.sh` proves both rules reject broken trees. The `isolation-profile-<role>` checks, evaluated by `scripts/ci/eval-systems.sh`, evaluate each profile alone with `core/`. Feature modules join the isolation checks when `features/` exists.
