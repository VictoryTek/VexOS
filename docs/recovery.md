# Backing up and restoring Uptime Kuma and Jellyfin

This is how to back up the data of the two services with [restic](https://restic.net), by hand, and how to get it back on a new install. The `vm-recovery` test runs the command blocks of this page: it backs up one machine and restores it on a second, clean one. No real machine has been through it yet ([#42](https://github.com/VictoryTek/VexOS/issues/42)). Scheduled backups are [#39](https://github.com/VictoryTek/VexOS/issues/39).

| Service | Data | In the backup |
|---|---|---|
| Uptime Kuma | `/var/lib/private/uptime-kuma` | Everything. `/var/lib/uptime-kuma` is only a link to it, and restic stores a link, not what it points to. |
| Jellyfin | `/var/lib/jellyfin` | Accounts, libraries, watch state and metadata. Not the media, and not the cache in `/var/cache/jellyfin`. |

Before you start:

- Open a root shell (`sudo -i`), and get restic with `nix shell nixpkgs#restic`.
- Mount the backup disk or share on `/mnt/backup`.
- Put a long password in `/root/restic-password`, readable by root only. Keep a copy somewhere else: without it the backup cannot be read.
- With only one of the two services enabled, remove the other from the blocks.

Each block stops at the first command that fails. They refuse to run while `/mnt/backup` is not a mount point, because the backup would then fill the system disk and be lost with it.

## Set up the repository

Once for each backup disk:

```bash
bash <<'END'
set -euo pipefail
export RESTIC_REPOSITORY=/mnt/backup/restic RESTIC_PASSWORD_FILE=/root/restic-password
mountpoint -q /mnt/backup
restic init
END
```

## Back up

The services stop for the length of the backup, so that their databases are whole, and start again even if it fails. A missing database ends the run before anything is stopped or saved: a data disk that did not mount would otherwise be backed up as an empty directory.

```bash
bash <<'END'
set -euo pipefail
export RESTIC_REPOSITORY=/mnt/backup/restic RESTIC_PASSWORD_FILE=/root/restic-password
mountpoint -q /mnt/backup
test -s /var/lib/jellyfin/data/jellyfin.db
test -s /var/lib/private/uptime-kuma/kuma.db
trap 'systemctl start jellyfin uptime-kuma' EXIT
systemctl stop jellyfin uptime-kuma
restic backup /var/lib/jellyfin /var/lib/private/uptime-kuma
END
```

## Restore

On the new install:

1. Enable the services (`vex service-enable jellyfin`, `vex service-enable uptime-kuma`). This creates their users and empty data. Until the restore is done, anyone on the LAN who opens one can create its administrator, so restore straight away.
2. Put media back where it was, or mount its share there: Jellyfin keeps each library's path.
3. Run the block. It restores the backup beside the new data and checks it, then swaps the two and gives the files to the user the service has on this machine, whose number may differ from the old one.

```bash
bash <<'END'
set -euo pipefail
export RESTIC_REPOSITORY=/mnt/backup/restic RESTIC_PASSWORD_FILE=/root/restic-password
mountpoint -q /mnt/backup
dirs=(/var/lib/jellyfin /var/lib/private/uptime-kuma)
for dir in "${dirs[@]}"; do
  test -d "$dir"
  rm -rf "$dir.restore"
  restic restore "latest:$dir" --path "$dir" --target "$dir.restore" --verify
done
systemctl stop jellyfin uptime-kuma
for dir in "${dirs[@]}"; do
  chown -R --reference="$dir" "$dir.restore"
  chmod --reference="$dir" "$dir.restore"
  aside="$(mktemp -d "$dir.aside.XXXXXX")"
  mv -T "$dir" "$aside"
  mv "$dir.restore" "$dir"
done
systemctl start jellyfin uptime-kuma
END
```

4. Log in to each service and open something you know is there. Then delete the `*.aside.*` directories in `/var/lib` and `/var/lib/private`.

If the block fails while restoring, nothing has changed: fix the cause and run it again. To go back to an older backup, replace `latest` with its ID from `restic snapshots`.
