# 0032. NAS sync jobs

Status: accepted

## Context

vexos-nix ran rsync jobs between mounted NAS paths (`vexos.server.nasSync`), with `--delete` on by default. A job waited only for the mounts the user listed for it. A disk or share that is not mounted leaves an empty directory: mirrored, it deletes the whole copy; written to, it fills the system disk.

## Decision

- `vexos.storage.nasSync` is a list of jobs, inert while empty, in every role. Each job is a `nas-sync-<name>` service, and a timer unless `schedule` is null. `delete` defaults to true, as in vexos-nix.
- Both ends are directories on the machine. A remote end is a share mounted through `storage.remote` ([ADR 0022](0022-network-settings.md)); rsync over SSH is not supported.
- The mounts come from the paths, not from a list the user keeps. Paths are followed through symlinks when the job runs. A run is refused when a declared mount under or over them is not mounted, when a listed ZFS pool is not imported or a dataset there is not mounted, when the source is empty or missing, or when the destination or `keepDeletedDir` is on the system disk's filesystem, its subvolumes such as `/home` included. A path on the mergerfs pool also needs every pool disk mounted and no unfinished recovery, and a mirror of it every disk it saw when it last started a copy: after `vex mergerfs-replace` or `mergerfs-remove` it is refused until the user removes `/var/lib/vexos/nas-sync-<name>.disks`. A source without a trailing slash that is a symlink is refused. A refused run is a failed unit, notified about.
- A mirror whose copy overlaps another job's copy is an invalid state.
- `keepDeletedDays` moves what a run deletes or overwrites into a dated folder of `keepDeletedDir`; only a complete run removes old ones.
- `extraOptions` are rsync flags passed as written.
- `vex nas-sync-status` and `vex nas-sync-now <name>` exist on machines with a job.

## Consequences

- A mirror that is meant to end up empty is refused; empty the destination by hand.
- Copying to a directory on the system disk is refused, also when that is wanted.
- A disk mounted by hand, which no setting declares, is not checked: only the empty source and system disk rules apply to it.
- A source that has lost part of its files, but is mounted and not empty, is mirrored as it is. `keepDeletedDays` is the way back.

- Overlapping destinations are compared as written; two jobs that reach one directory through a symlink are not caught.
- A disk formatted or emptied under the same filesystem UUID is not noticed.

## Enforced by

`tests/vm/nas-sync.nix` (`vm-nas-sync`) runs a mirror, its kept copies and the refusals; `tests/state-invalid/nas-sync-*.json` are refused by both `vexctl` and Nix.
