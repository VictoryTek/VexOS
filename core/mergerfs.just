# Recipes for a mergerfs pool (docs/adr/0031-mergerfs-snapraid.md).

# Space on the pool and on each of its disks.
[group('mergerfs')]
mergerfs-status:
    df -h --output=target,size,used,avail,pcent,source | grep -E '^(Mounted|/storage |/mnt/(disk|parity)[0-9])'

# Put an empty disk in the place of a failed one, named as disk2 or parity1.
[group('mergerfs')]
[arg('name', pattern='(disk|parity)[0-9]+')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
mergerfs-replace name disk:
    sudo vexctl mergerfs replace {{ quote(name) }} {{ quote(disk) }} --rebuild

# Take a disk out of the pool. Its files stay on it and leave /storage. With parity, the others are read first.
[confirm('Files on this disk leave /storage and the shares of it. Remove it?')]
[group('mergerfs')]
[arg('name', pattern='(disk|parity)[0-9]+')]
mergerfs-remove name:
    sudo vexctl mergerfs remove {{ quote(name) }} --rebuild

# Take a pool disk out though files on other disks changed since the last sync.
[confirm('Files deleted or changed on the other disks since the last sync can no longer be restored. Remove the disk?')]
[group('mergerfs')]
[arg('name', pattern='disk[0-9]+')]
mergerfs-remove-force name:
    sudo vexctl mergerfs remove {{ quote(name) }} --force --rebuild
