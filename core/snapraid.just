# SnapRAID recipes (docs/adr/0031-mergerfs-snapraid.md).

# State of the parity and of the last check.
[group('SnapRAID')]
snapraid-status:
    sudo snapraid status

# Refresh the parity now. This also runs daily.
[group('SnapRAID')]
snapraid-sync:
    sudo systemctl start snapraid-sync.service

# Check part of the data against the parity now. This also runs weekly.
[group('SnapRAID')]
snapraid-scrub:
    sudo systemctl start snapraid-scrub.service

# After mergerfs-replace of a pool disk: restore its files from the parity, as of the last sync. No sync runs until it has finished.
[group('SnapRAID')]
[arg('name', pattern='disk[0-9]+')]
snapraid-recover name:
    sudo vexctl mergerfs recover {{ quote(name) }}

# Give up the files a recovery could not restore, so that syncs run again.
[confirm('Files still missing are dropped from the parity at the next sync, for good. Go on?')]
[group('SnapRAID')]
snapraid-recover-done:
    sudo vexctl mergerfs recover-done

# Write all parity again from the pool, after replacing a parity disk or adding a second one.
[confirm('Until this ends, a failed pool disk cannot be restored. Rebuild the parity?')]
[group('SnapRAID')]
snapraid-rebuild-parity:
    sudo vexctl mergerfs rebuild-parity
