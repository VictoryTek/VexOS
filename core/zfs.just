# ZFS pool recipes (docs/adr/0030-zfs-pools.md). Disks are named by their
# /dev/disk/by-id path, which `vex disks` shows.

# Every disk, its by-id name and what is on it.
[group('ZFS')]
disks:
    lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS,ID-LINK

# Imported pools and their health.
[group('ZFS')]
zfs-status:
    zpool status

# Datasets, their space and where they are mounted.
[group('ZFS')]
zfs-datasets:
    zfs list

# Create a pool mounted at /<name>. Layout as zpool takes it: disks alone, or mirror/raidz/raidz2 and disks.
[group('ZFS')]
[positional-arguments]
zfs-create name *layout:
    sudo vexctl zfs create --rebuild "$@"

# Show the pools on the connected disks that are not imported.
[group('ZFS')]
zfs-find:
    sudo zpool import -d /dev/disk/by-id

# Import an existing pool, and on every boot from now on.
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-import name:
    sudo vexctl zfs import {{ quote(name) }} --rebuild

# Import a pool another machine last used. Only if that machine is not using its disks.
[confirm('Two machines writing one pool destroy it. Force the import?')]
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-import-force name:
    sudo vexctl zfs import {{ quote(name) }} --force --rebuild

# Release a pool, keeping its data, to move its disks elsewhere.
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-export name:
    sudo vexctl zfs export {{ quote(name) }} --rebuild

# Destroy a pool and all its data.
[confirm('Every file, dataset and snapshot in the pool is lost for good. Destroy it?')]
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-destroy name:
    sudo vexctl zfs destroy {{ quote(name) }} --rebuild

# Check all data of a pool now.
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-scrub name:
    sudo zpool scrub {{ quote(name) }}

# Stop a running check.
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-scrub-stop name:
    sudo zpool scrub -s {{ quote(name) }}

# Reset a pool's error counts, after fixing their cause.
[group('ZFS')]
[arg('name', pattern='[A-Za-z][A-Za-z0-9_.-]*')]
zfs-clear name:
    sudo zpool clear {{ quote(name) }}

# Replace a disk of a pool; zfs-status names the old one.
[group('ZFS')]
[positional-arguments]
zfs-replace name old new:
    sudo zpool replace -- "$1" "$2" "$3"

# Add disks to a pool for more space, laid out like the disks it has. This cannot be undone.
[confirm('Disks added to a pool cannot be taken out again. Add them?')]
[group('ZFS')]
[positional-arguments]
zfs-add name *layout:
    sudo zpool add "$@"

# Add another copy of a disk: a single disk becomes a mirror.
[group('ZFS')]
[positional-arguments]
zfs-attach name existing new:
    sudo zpool attach -- "$1" "$2" "$3"

# Take one copy out of a mirror.
[group('ZFS')]
[positional-arguments]
zfs-detach name disk:
    sudo zpool detach -- "$1" "$2"

# Erase what a disk holds, so that it can join a pool.
[confirm('Everything on the disk is lost for good. Erase it?')]
[group('ZFS')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
disk-wipe disk:
    sudo wipefs -a {{ quote(disk) }}
