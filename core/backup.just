# Backup recipes (docs/adr/0029-restic-backups.md).

# Create the backup repository, once for each backup disk, share or server.
[group('Backup')]
backup-init:
    sudo vexctl backup init

# Back up every enabled service now; its services stop for the moment.
[group('Backup')]
backup-now:
    sudo systemctl start vexos-backup.service

# List the backups that can be restored.
[group('Backup')]
backups:
    sudo vexctl backup list

# Replace a service's data with its newest backup, or with one from `vex backups`.
[group('Backup')]
[arg('name', pattern='[a-z0-9][a-z0-9-]*')]
[arg('snapshot', pattern='latest|[0-9a-f]+')]
restore-service name snapshot='latest':
    sudo vexctl backup restore {{ quote(name) }} --snapshot {{ quote(snapshot) }}
