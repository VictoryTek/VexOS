# 0030. ZFS pools, listed in the state file

Status: accepted

## Context

vexos-nix loaded ZFS on every server, pinned the server kernel to LTS for it, fell back to placeholder host ids that a check rejected, and kept the pools to import in a generated `/etc/nixos/zfs-pools.nix`. Two interactive scripts made and managed pools; creating one wiped the chosen disks first. A pool imports at boot only when the configuration names it, and ZFS tells machines apart by `networking.hostId`, so both have to survive a reinstall or a move from vexos-nix.

## Decision

This adds a storage category, local pools, set up by settings in `core/zfs.nix`, off by default, on any role:

- `vexos.storage.zfs.enable`, `hostId` and `pools`, in the state file. The host id comes from the machine id or from the value the machine had, stays unless another is given, and applies whether ZFS is on or not.
- `vexctl zfs` ([ADR 0016](0016-vex-recipes.md)) runs `zpool create`, `import`, `export` and `destroy` and keeps the list. A new disk is a `/dev/disk/by-id` path with no signature at all: ZFS itself overwrites an MBR-partitioned disk without `-f`. Erasing one is its own recipe with a confirmation. `destroy` asks for the pool's name again.
- `vexctl zfs add`, `attach` and `replace` check their new disks the same way. Scrub, clear and detach are one `zpool` command each, as recipes.
- Listed pools are imported at boot and scrubbed monthly. No import is forced.
- The kernel stays the machine's own setting; a build fails when ZFS does not support it.
- A service that reads media from a pool (`jellyfin.mediaMounts`) starts only if every ZFS dataset due to mount at boot did and the pool's directory is a mount. A dataset set `canmount=noauto` is not waited for.

The one-time import of vexos-nix's settings ([ADR 0020](0020-migration-from-vexos-nix.md)) is not decided here. Until it exists, a machine that moves over turns ZFS on with the `networking.hostId` from its `host.nix` (`vex zfs-enable <id>`), reboots, then imports its pools (`vex zfs-import <name>`).

## Consequences

- A server without pools carries no ZFS module, and a desktop can have a pool.
- A pool keeps working across a reinstall when the host id is entered again; without it the import needs `vex zfs-import-force`.
- Turning ZFS on takes effect at the next boot: `modprobe` looks for modules in the booted system, so `vexctl` does not switch to it live.
- A pool is mounted at `/<name>`. A dataset moved elsewhere with its `mountpoint` property is not seen by `jellyfin.mediaMounts`.
- A missing pool delays boot by about a minute while its import retries.
- Pool data is not in the backups of [ADR 0029](0029-restic-backups.md).

## Enforced by

The `server-zfs` fixture; the assertions in `core/zfs.nix`; `tests/state-invalid/zfs-*.json`; the `service-mounts` check; the `vexctl` CLI tests; and the `vm-zfs` test, which boots with the pool missing, creates it, reboots, runs the recipes, exports, imports and destroys.
