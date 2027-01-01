# The disk recipes every machine has, for the pools of ZFS
# (docs/adr/0030-zfs-pools.md) and mergerfs (docs/adr/0031-mergerfs-snapraid.md).

# Every disk, its by-id name and what is on it.
[group('Disks')]
disks:
    lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS,ID-LINK

# Erase what a disk holds, so that it can join a pool.
[confirm('Everything on the disk is lost for good. Erase it?')]
[group('Disks')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
disk-wipe disk:
    sudo wipefs -a {{ quote(disk) }}
