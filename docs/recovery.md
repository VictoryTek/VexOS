# Backing up and restoring the services

The data of the services is backed up with [restic](https://restic.net). This page sets that up and gets the data back on a new install. The `vm-recovery` test runs the command blocks under "Create the repository", "Back up" and "Restore": it backs up one machine and restores it on a second, clean one. No real machine has been through it yet ([#42](https://github.com/VictoryTek/VexOS/issues/42)). The design is in [ADR 0029](adr/0029-restic-backups.md).

| Service | In the backup | Not in it |
|---|---|---|
| AdGuard Home | `/var/lib/private/AdGuardHome`: settings, password, query log and statistics | |
| Cockpit | SMB shares and their passwords (`/var/lib/samba`), NFS exports (`/etc/exports.d`) | The shared files |
| Dockhand | `/var/lib/dockhand` | The containers' volumes elsewhere |
| Jellyfin | `/var/lib/jellyfin`: accounts, libraries, watch state, metadata | Media, the cache |
| Nginx Proxy Manager | `/var/lib/nginx-proxy-manager`: hosts and certificates | |
| ntfy | `/var/lib/private/ntfy-sh`: users, tokens and cached messages | |
| Pi-hole | `/var/lib/pihole`: lists, domains, password and query log | |
| Scrutiny | `/var/lib/private/scrutiny` and InfluxDB's `/var/lib/influxdb2`: disks, settings and results | |
| Unbound | Only its DNSSEC root key | |
| Uptime Kuma | Its database and settings | |

## Turn backups on

Mount the backup disk or share, here on `/mnt/backup`. Use one repository for each machine. Then make a password, readable by root only, and keep a copy somewhere else: without it the backups cannot be read.

```bash
sudo sh -c 'umask 077; head -c 32 /dev/urandom | base64 > /root/restic-password'
sudo vexctl set backup.passwordFile /root/restic-password
sudo vexctl set backup.repository /mnt/backup/restic --rebuild
```

An `sftp:` or `rest:` address works in place of the directory. `backup.schedule` changes when the backup runs (default `daily`).

## Create the repository

Once for each backup disk. It refuses a directory on the system's own filesystem, but not one on another partition of the same disk: use a separate disk, or the backups are lost with it.

```bash
vex backup-init
```

## Back up

The timer does this; to run it now:

```bash
vex backup-now
```

Each service stops while its data is read, then starts again. A service whose database is missing, as with its disk not mounted, is skipped and the run fails; the others are still saved. A run that could not read every file fails too, and its snapshot is never restored. Failures are in `journalctl -u vexos-backup` and reach [ntfy](options.md) when that is set up.

`vex backups` lists what can be restored. Seven daily, four weekly and three monthly backups of each service are kept.

## Restore

On the new install:

1. Enable the services (`vex service-enable jellyfin` and so on). This creates their users and empty data. Until the restore is done, anyone on the LAN who opens one can create its administrator, so restore straight away.
2. Put media back where it was, or mount its share there: Jellyfin keeps each library's path. For Cockpit, make the shared folders again: the NFS server refuses an export of a missing one.
3. Mount the backup disk and put the password back in its file. Turn the timer off first, so that no backup of the new, empty data displaces the old ones: `sudo vexctl set backup.schedule null`. Then set `backup.passwordFile` and `backup.repository` as above. Do not create the repository again, and do not run a backup yet.
4. Restore each service you enabled. The block names two; the others are `adguard`, `cockpit`, `dockhand`, `nginx-proxy-manager`, `ntfy`, `pihole`, `scrutiny` and `unbound`.

```bash
vex restore-service jellyfin
vex restore-service uptime-kuma
```

5. Log in to each service and open something you know is there. Then delete the `*.aside.*` directories named by the restore, and turn the timer on again: `sudo vexctl unset backup.schedule --rebuild`.

`vex restore-service jellyfin <id>` goes back to an older backup, with an ID from `vex backups`.

If a restore fails while reading the backup, the data has not changed and the service stays stopped: fix the cause and run it again. A restore that was cut off can leave a `.restore.*` directory beside the data, holding a partial copy or the old data; look before deleting it.
