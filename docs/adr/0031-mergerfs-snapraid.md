# 0031. A mergerfs pool with SnapRAID parity

Status: accepted

## Context

vexos-nix offered a second storage tier beside ZFS, for media on disks of mixed sizes added one at a time: a mergerfs union of separately formatted disks, with SnapRAID parity. Scripts formatted the disks and wrote `/etc/nixos/storage-pool.nix`. `server/nas.nix` turned on Cockpit and its plugins and picked ZFS or mergerfs.

## Decision

The pool is set up by settings in `core/mergerfs.nix`, off while no disk is listed, on any role:

- `vexos.storage.mergerfs.disks` and `parity`, in the state file, name each disk and its filesystem's UUID. A disk keeps its name, its mount at `/mnt/<name>` and SnapRAID's name for it when another leaves the list.
- `vexctl mergerfs` ([ADR 0016](0016-vex-recipes.md)) changes the lists. `add` and `replace` format with ext4 only a `/dev/disk/by-id` disk with no signature, as for ZFS ([ADR 0030](0030-zfs-pools.md)). `adopt` lists a disk with the ext4 or xfs filesystem it has. A parity disk smaller than a pool disk is refused.
- The pool is `/storage`, and it is mounted only while every pool disk is. Otherwise a new file could land on the system disk and hide there once the disk is back.
- SnapRAID refuses a parity that names a disk its configuration does not, so `vexctl mergerfs remove` first syncs with an empty directory in the disk's place, as the SnapRAID manual has it. It first stops the SnapRAID timers, which the rebuild starts again, and refuses while files on the other disks were deleted or changed since the last sync (`vex mergerfs-remove-force` goes on).
- `vexctl mergerfs recover`, `rebuild-parity` and `remove`, and adding the first parity disk, need the listed disks mounted: SnapRAID takes the directory of an absent disk for an empty disk. `recover` and `rebuild-parity` also need the running SnapRAID to name exactly those disks.
- Adding the first parity disk deletes the file lists an earlier parity left on the pool disks. A further parity disk, or a new one in place of a failed one, is written by `vex snapraid-rebuild-parity`.
- While `recover` runs, and after one that failed or was interrupted, a marker keeps sync and scrub from running: a sync would drop the files not yet restored from the parity.
- With parity disks, SnapRAID syncs daily and scrubs weekly, and only with every disk mounted. A failure is posted to the ntfy topic, if one is set.
- Management in a browser is the Cockpit service ([ADR 0017](0017-service-catalog.md)). There is no setting for a whole NAS and none that picks a backend: ZFS and mergerfs are each on when set up.

The one-time import of vexos-nix's `storage-pool.nix` ([ADR 0020](0020-migration-from-vexos-nix.md)) is not decided here. Until it exists, a machine that moves over adopts its disks in the order of their old `/mnt/diskN` and `/mnt/parityN` numbers.

## Consequences

- One failed or missing disk takes `/storage` away until it is replaced or removed; the others still hold their files at `/mnt/<name>`. A share of `/storage` then shows an empty directory, and a write to it lands on the system disk.
- A disk unmounted by hand while the pool is mounted does not take the pool down, and new files can land in its empty directory.
- A removal whose rebuild fails leaves the SnapRAID timers stopped; `vex rebuild` finishes it.
- Files changed since the last sync are not protected. Parity is not a backup, and the pool is not in the backups of [ADR 0029](0029-restic-backups.md).
- An NFS export of `/storage` needs an `fsid=` option, as for any FUSE filesystem.

## Enforced by

The `server-mergerfs` fixture; the assertions in `core/mergerfs.nix`; `tests/state-invalid/mergerfs-*.json`; the `vexctl` CLI tests; and the `vm-mergerfs` test, which adds disks, syncs, loses a disk, replaces it, restores its files and removes a disk.
