# Scheduled rsync copies between directories on this machine, such as two
# mounted NAS shares (docs/adr/0032-nas-sync-jobs.md). Inert while the list is
# empty. tests/vm/nas-sync.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  jobs = config.vexos.storage.nasSync;
  zfs = config.vexos.storage.zfs.enable;
  poolDisks = map (d: "/mnt/${d.name}") config.vexos.storage.mergerfs.disks;
  poolIds = map (d: d.uuid) config.vexos.storage.mergerfs.disks;

  names = map (j: j.name) jobs;
  pathsOf =
    j:
    [
      j.source
      j.destination
    ]
    ++ lib.optional (j.keepDeletedDir != null) j.keepDeletedDir;

  asDir = path: lib.removeSuffix "/" path + "/";
  # Whether one directory is, or is inside, the other.
  overlap = a: b: lib.hasPrefix (asDir a) (asDir b) || lib.hasPrefix (asDir b) (asDir a);

  # Where rsync puts the source: its contents after a trailing slash, otherwise a
  # directory named after it.
  targetOf =
    j:
    if lib.hasSuffix "/" j.source then
      j.destination
    else
      asDir j.destination + lib.last (lib.splitString "/" j.source);

  # rsync's -n, on its own or in a bundle, changes nothing. Taking a bundle
  # with an n for one errs towards keeping copies.
  dryRun = j: lib.any (o: o == "--dry-run" || builtins.match "-[^-]*n.*" o != null) j.extraOptions;

  # Whether a run deletes from the destination.
  mirrors = j: j.delete || lib.any (o: o == "--del" || lib.hasPrefix "--delete" o) j.extraOptions;

  declared = lib.filter (m: m != "/") (map (f: f.mountPoint) (lib.attrValues config.fileSystems));
  mountsOf = j: lib.filter (m: lib.any (overlap m) (pathsOf j)) declared;

  # A disk that did not mount leaves an empty directory: a mirror of it deletes
  # the copy, and a copy into it fills the system disk. Each run therefore
  # checks what it is about to read and write, following symlinks, and a refusal
  # is a failed unit, which is notified about.
  script =
    j:
    let
      # The pool's disks at the last run of this mirror.
      seen = "/var/lib/vexos/${unit j}.disks";
    in
    ''
      set -euo pipefail
      shopt -s inherit_errexit

      fail() {
        echo "nas-sync ${j.name}: $*" >&2
        exit 1
      }

      # Whether one directory is, or is inside, the other.
      overlap() {
        [[ "''${1%/}/" == "''${2%/}/"* || "''${2%/}/" == "''${1%/}/"* ]]
      }

      source=$(realpath -m -- ${lib.escapeShellArg j.source})
      # rsync would copy the link itself and nothing behind it.
      if [[ ${lib.escapeShellArg j.source} != */ && -L ${lib.escapeShellArg j.source} ]]; then
        fail ${lib.escapeShellArg "${j.source} is a symlink; end the source with a slash to copy what it leads to"}
      fi

      destination=$(realpath -m -- ${lib.escapeShellArg j.destination})
      written=("$destination")
    ''
    + lib.optionalString (j.keepDeletedDir != null) ''
      kept=$(realpath -m -- ${lib.escapeShellArg j.keepDeletedDir})
      written+=("$kept")
      if overlap "$kept" "$source" || overlap "$kept" "$destination"; then
        fail "keepDeletedDir leads into the source or destination"
      fi
    ''
    + ''
      if overlap "$source" "$destination"; then
        fail "the source and destination lead inside one another"
      fi
    ''
    + lib.optionalString zfs ''

      # A pool that did not import is in no list of datasets.
      for pool in ${lib.escapeShellArgs config.vexos.storage.zfs.pools}; do
        zpool list -H "$pool" >/dev/null || fail "the ZFS pool $pool is not imported"
      done
      datasets=$(zfs list -H -t filesystem -o mounted,canmount,mountpoint)
      while IFS=$'\t' read -r mounted canmount mountpoint; do
        [[ $mounted == no && $canmount != off && $mountpoint == /* ]] || continue
        for path in ${lib.escapeShellArgs (pathsOf j)} "$source" "''${written[@]}"; do
          if overlap "$path" "$mountpoint"; then
            fail "the ZFS dataset at $mountpoint is not mounted"
          fi
        done
      done <<<"$datasets"
    ''
    + ''

      for mount in ${lib.escapeShellArgs declared}; do
        # As written too: what a missed mount uncovers may link elsewhere.
        for path in ${lib.escapeShellArgs (pathsOf j)} "$source" "''${written[@]}"; do
          overlap "$path" "$mount" || continue
          # Looking inside mounts an automounted share.
          stat -- "$mount/." >/dev/null || fail "$mount is not mounted"
          findmnt -rn -o FSTYPE --mountpoint "$mount" | grep -qvx autofs || fail "$mount is not mounted"
        done
      done

    ''
    + lib.optionalString (poolDisks != [ ]) ''

      # The pool is its disks: one unmounted by hand, or replaced and not yet
      # recovered, is missing files that a mirror would then delete.
      pooled=0
      for path in ${lib.escapeShellArgs (pathsOf j)} "$source" "''${written[@]}"; do
        if overlap "$path" /storage; then pooled=1; fi
      done
      if ((pooled)); then
        [[ ! -e /var/lib/vexos/snapraid-recovering ]] || fail "a SnapRAID recovery is not finished"
        for disk in ${lib.escapeShellArgs poolDisks}; do
          mountpoint -q -- "$disk" || fail "$disk is not mounted"
        done
      fi
    ''
    + lib.optionalString (mirrors j) ''

      # A disk replaced or removed takes its files off the pool, and a mirror
      # of the pool would then delete them from the copy too.
      disks=${lib.escapeShellArg seen}
      pooled_source=0
      if overlap ${lib.escapeShellArg j.source} /storage || overlap "$source" /storage; then
        pooled_source=1
        if [[ -e $disks ]]; then
          while read -r id; do
            [[ " ${toString poolIds} " == *" $id "* ]] \
              || fail "a pool disk was replaced or removed since the last run: restore what you want kept, then: sudo rm $disks"
          done <"$disks"
        fi
      fi
    ''
    + ''

      [[ -d $source ]] || fail "$source is not a directory"
      entries=$(find "$source/" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)
      [[ -n $entries ]] || fail "$source is empty"

      # By device number, which every subvolume of the system disk shares.
      system=$(findmnt -n -o MAJ:MIN --target /)
      for path in "''${written[@]}"; do
        while [[ ! -e $path ]]; do path=$(dirname -- "$path"); done
        device=$(findmnt -n -o MAJ:MIN --target "$path")
        [[ $device != "$system" ]] || fail "$path is on the system disk"
      done

      options=(${
        lib.escapeShellArgs (
          [
            "-a"
            "--partial"
            "-v"
          ]
          ++ lib.optional j.delete "--delete"
          ++ j.extraOptions
        )
      })
    ''
    + lib.optionalString (j.keepDeletedDir != null) ''
      mkdir -p -- "$kept"
      # A folder of its own for each run.
      folder=$(mktemp -d "$kept/$(date +%F_%H%M%S)_XXXXXX")
      options+=(--backup "--backup-dir=$folder")
    ''
    + lib.optionalString (poolIds != [ ] && mirrors j) ''

      # Before the copy, so an interrupted first run is covered too. Renamed
      # into place: a record cut short would let a missing disk pass.
      if ((pooled_source)); then
        mkdir -p /var/lib/vexos
        printf '%s\n' ${lib.escapeShellArgs poolIds} >"$disks.new"
        sync "$disks.new"
        mv -- "$disks.new" "$disks"
      fi
    ''
    + ''
      status=0
      rsync "''${options[@]}" -- ${lib.escapeShellArg j.source} ${lib.escapeShellArg j.destination} || status=$?
    ''
    + lib.optionalString (j.keepDeletedDir != null) ''
      rmdir --ignore-fail-on-non-empty -- "$folder"
    ''
    + ''
      # 24: files vanished from the source during the run.
      ((status == 0 || status == 24)) || exit "$status"
    ''
    + lib.optionalString (j.keepDeletedDir != null && !(dryRun j)) ''

      # Only after a complete run. By name: rsync gives the folders the times of
      # the originals.
      ((status == 0)) || exit 0
      cutoff=$(date -d "${toString j.keepDeletedDays} days ago" +%F_%H%M%S)
      for old in "$kept"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]_??????; do
        [[ -d $old && ''${old##*/} < $cutoff ]] || continue
        # Deleting through a mount would delete what is mounted there.
        targets=$(findmnt -rn -o TARGET)
        while read -r target; do
          printf -v target '%b' "$target"
          [[ "$target/" != "$old/"* ]] || continue 2
        done <<<"$targets"
        rm -rf --one-file-system -- "$old"
      done
    '';

  unit = j: "nas-sync-${j.name}";
  timed = lib.filter (j: j.schedule != null) jobs;

  status = pkgs.writeText "nas-sync-status.just" ''
    # The last result and next run of every nas-sync job.
    [group('Storage')]
    nas-sync-status:
        -systemctl status --no-pager --lines=5 ${
          lib.concatMapStringsSep " " (j: "${unit j}.service") jobs
          + lib.concatMapStrings (j: " ${unit j}.timer") timed
        }
  '';
in
{
  config = lib.mkIf (jobs != [ ]) {
    assertions = [
      {
        assertion = lib.allUnique names;
        message = "Two jobs of vexos.storage.nasSync have the same name.";
      }
      {
        assertion = lib.all (j: !(overlap j.source j.destination)) jobs;
        message = "A job of vexos.storage.nasSync has its source and destination inside one another.";
      }
      {
        assertion = lib.all (j: (j.keepDeletedDays == null) == (j.keepDeletedDir == null)) jobs;
        message = "In vexos.storage.nasSync, keepDeletedDays and keepDeletedDir go together.";
      }
      {
        assertion = lib.all (
          j:
          lib.all (
            other: other.name == j.name || !(mirrors j) || !(overlap (targetOf j) (targetOf other))
          ) jobs
        ) jobs;
        message = "Two jobs of vexos.storage.nasSync copy into one another, and a mirror among them would delete the other's files.";
      }
      {
        # Another job's mirror would delete the kept copies, or its pruning
        # would remove them.
        assertion = lib.all (
          j:
          j.keepDeletedDir == null
          || lib.all (
            other:
            !(overlap j.keepDeletedDir other.source)
            && !(overlap j.keepDeletedDir other.destination)
            && (
              other.name == j.name
              || other.keepDeletedDir == null
              || !(overlap j.keepDeletedDir other.keepDeletedDir)
            )
          ) jobs
        ) jobs;
        message = "A keepDeletedDir of vexos.storage.nasSync is outside every job's source and destination, and no two jobs share one.";
      }
    ];

    # systemd only warns about a timer it cannot read, and the job would never run.
    system.checks = map (
      j:
      pkgs.runCommand "${unit j}-schedule" { } ''
        ${config.systemd.package}/bin/systemd-analyze calendar ${lib.escapeShellArg j.schedule}
        touch $out
      ''
    ) timed;

    programs.vex.fragments = [
      ./nas-sync.just
      status
    ];

    systemd.services = lib.listToAttrs (
      map (j: {
        name = unit j;
        value = {
          description = "NAS sync job ${j.name}";
          onFailure = [ "notify-failure@%n.service" ];
          # Wants, not Requires: a mount that fails leaves the unit to run, fail
          # and notify.
          unitConfig.WantsMountsFor = pathsOf j ++ mountsOf j;
          wants = lib.optional zfs "zfs-mount.service";
          after = lib.optional zfs "zfs-mount.service";
          # A switch never restarts a copy half way.
          restartIfChanged = false;
          path = [
            pkgs.rsync
            pkgs.util-linux
          ]
          ++ lib.optional zfs config.boot.zfs.package;
          script = script j;
          serviceConfig = {
            Type = "oneshot";
            Nice = 19;
            IOSchedulingClass = "idle";
          };
        };
      }) jobs
    );

    systemd.timers = lib.listToAttrs (
      map (j: {
        name = unit j;
        value = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = j.schedule;
            Persistent = true;
          };
        };
      }) timed
    );
  };
}
