# The mergerfs recipes every machine has (docs/adr/0031-mergerfs-snapraid.md):
# adding the first disk is one of them. `vex disks` shows the disk paths.

# Format an empty disk and add it to the pool at /storage.
[group('mergerfs')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
mergerfs-add disk:
    sudo vexctl mergerfs add {{ quote(disk) }} --rebuild

# Add a disk that already has an ext4 or xfs filesystem, keeping its files.
[group('mergerfs')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
mergerfs-adopt disk:
    sudo vexctl mergerfs adopt {{ quote(disk) }} --rebuild

# Format an empty disk as SnapRAID parity, at least as large as the largest pool disk.
[group('mergerfs')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
mergerfs-add-parity disk:
    sudo vexctl mergerfs add {{ quote(disk) }} --parity --rebuild

# Add a parity disk that already holds the parity, such as after a reinstall.
[group('mergerfs')]
[arg('disk', pattern='/dev/disk/by-id/[A-Za-z0-9._:+-]+')]
mergerfs-adopt-parity disk:
    sudo vexctl mergerfs adopt {{ quote(disk) }} --parity --rebuild
