# 0029. Restic backups of the services' data

Status: accepted

## Context

vexos-nix backed up the enabled services with the NixOS restic module: one unit, one snapshot for all of them, running services and `initialize = true`. A backup disk that was not mounted got a new repository on the system disk, a data disk that was not mounted was saved as an empty directory until retention dropped the good snapshots, and a run that could not read every file looked like any other snapshot. The module's unit has no step between backup and pruning where a run can be marked.

## Decision

This adds a service category, backups, set up by settings and not by a catalog entry: `vexos.backup.repository` turns it on, `vexos.backup.passwordFile` and `vexos.backup.schedule` go with it.

- `vexctl backup` does the work ([ADR 0016](0016-vex-recipes.md)): `init`, `now`, `list` and `restore`, behind `vex backup-init`, `backup-now`, `backups` and `restore-service`. A systemd timer runs `now`.
- Each service module registers its data: directories, the units that write them and a file that shows the data is there. A build fails when an enabled service has registered nothing.
- A service has its own snapshots. Its units stop while the data is read, so its database is whole, and a missing or empty required file skips it and fails the run.
- A snapshot is tagged `complete` only when restic read every file. Retention (7 daily, 4 weekly, 3 monthly) and restore use only those.
- Only `init` creates a repository, and it refuses a local path on the system's filesystem. Another partition of the same disk is not detected.
- Restore stops the service, restores beside the data, then swaps the two and leaves the old copy. Services whose user number differs between machines get their files re-owned.

## Consequences

- Turning on a service puts its data in the backup, with no list to edit.
- A service is down for the length of its own backup.
- Nothing dumps a database: a stopped database's files are a whole copy, where vexos-nix dumped running ones with `pg_dump` or `mariadb-dump`. A service with a database server registers that server's unit and data too. The copy is read by the same major version of the database only, which the service's pinned package or image keeps.
- One repository holds one machine: retention and `latest` do not tell machines apart.
- Cloud repositories that need credentials from the environment, extra directories and excludes have no setting. `services.restic.backups` in `local.nix` covers them.
- Not backed up: media, shared folders' contents, `/home`, and the containers Dockhand manages.

## Enforced by

The assertion in `core/backup.nix`; the `vexctl` CLI tests for the order of a run, the partial and missing-data cases, `init` and restore; the `vm-recovery` test, which runs the commands of [recovery.md](../recovery.md) for every service on two machines.
