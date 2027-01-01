# The ZFS recipe every machine has (docs/adr/0030-zfs-pools.md).

# Turn on ZFS; reboot before using it. A machine from vexos-nix gives the hostId in its host.nix.
[group('ZFS')]
[arg('host_id', pattern='([0-9a-f]{8})?')]
zfs-enable host_id='':
    sudo vexctl zfs enable --host-id={{ quote(host_id) }} --rebuild
