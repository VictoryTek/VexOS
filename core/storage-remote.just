# Remote storage recipes (docs/adr/0022-network-settings.md).

# List the NFS and CIFS shares mounted from other machines.
[group('Storage')]
remote-storage-list:
    vexctl remote-storage list

# Mount an NFS export from a server and apply it.
[group('Storage')]
[arg('server', pattern='[A-Za-z0-9][A-Za-z0-9.:-]*')]
[arg('export', pattern='/[A-Za-z0-9._/-]+', help='/tank/media')]
[arg('mount_point', pattern='/[A-Za-z0-9._/-]+', help='/mnt/nas-media')]
remote-storage-attach-nfs server export mount_point:
    sudo vexctl remote-storage attach --type nfs --server {{ quote(server) }} --export {{ quote(export) }} --mount-point {{ quote(mount_point) }} --rebuild

# Mount a CIFS (SMB) share and apply it; the credentials file holds username= and password= lines.
[group('Storage')]
[arg('server', pattern='[A-Za-z0-9][A-Za-z0-9.:-]*')]
[arg('share', pattern='[A-Za-z0-9][A-Za-z0-9._-]*')]
[arg('mount_point', pattern='/[A-Za-z0-9._/-]+', help='/mnt/nas-backup')]
[arg('credentials_file', pattern='/[A-Za-z0-9._/-]+', help='/etc/nixos/nas-credentials')]
remote-storage-attach-cifs server share mount_point credentials_file:
    sudo vexctl remote-storage attach --type cifs --server {{ quote(server) }} --export {{ quote(share) }} --mount-point {{ quote(mount_point) }} --credentials-file {{ quote(credentials_file) }} --rebuild

# Unmount a share and forget it.
[group('Storage')]
[arg('mount_point', pattern='/[A-Za-z0-9._/-]+')]
remote-storage-detach mount_point:
    sudo vexctl remote-storage detach {{ quote(mount_point) }} --rebuild
