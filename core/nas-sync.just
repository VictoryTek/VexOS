# NAS sync recipes (docs/adr/0032-nas-sync-jobs.md).

# Run one nas-sync job now and wait for it.
[group('Storage')]
[arg('name', pattern='[a-z0-9][a-z0-9-]*')]
nas-sync-now name:
    sudo systemctl start {{ quote('nas-sync-' + name + '.service') }}
