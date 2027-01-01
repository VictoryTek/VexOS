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

  # The declared mounts a job's directories are on or hold.
  mountsOf =
    j:
    lib.filter (m: m != "/" && lib.any (overlap m) (pathsOf j)) (
      map (f: f.mountPoint) (lib.attrValues config.fileSystems)
    );

  # A disk that did not mount leaves an empty directory: a mirror of it deletes
  # the copy, and a copy into it fills the system disk. Each run therefore
  # checks what it is about to read and write, and a refusal is a failed unit,
  # which is notified about.
  script =
    j:
    ''
      set -euo pipefail
      shopt -s inherit_errexit

      fail() {
        echo "nas-sync ${j.name}: $*" >&2
        exit 1
      }

      for mount in ${lib.escapeShellArgs (mountsOf j)}; do
        # Reading it mounts an automounted share.
        ls -- "$mount/" >/dev/null || fail "$mount is not mounted"
        findmnt -rn -o FSTYPE --mountpoint "$mount" | grep -qvx autofs || fail "$mount is not mounted"
      done
    ''
    + lib.optionalString zfs ''
      datasets=$(zfs list -H -t filesystem -o mounted,canmount,mountpoint)
      while IFS=$'\t' read -r mounted canmount mountpoint; do
        [[ $mounted == no && $canmount == on && $mountpoint == /* ]] || continue
        for path in ${lib.escapeShellArgs (pathsOf j)}; do
          if [[ "''${path%/}/" == "$mountpoint/"* || "$mountpoint/" == "''${path%/}/"* ]]; then
            fail "the ZFS dataset at $mountpoint is not mounted"
          fi
        done
      done <<<"$datasets"
    ''
    + ''
      source=${lib.escapeShellArg j.source}
      [[ -d $source ]] || fail "$source is not a directory"
      entries=$(find "$source/" -mindepth 1 -maxdepth 1 ! -name lost+found -print -quit)
      [[ -n $entries ]] || fail "$source is empty"

      for path in ${lib.escapeShellArgs (lib.drop 1 (pathsOf j))}; do
        while [[ ! -e $path ]]; do path=$(dirname -- "$path"); done
        [[ $(findmnt -n -o TARGET -T "$path") != / ]] || fail "$path is on the system disk"
      done

    ''
    + ''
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
      kept=${lib.escapeShellArg j.keepDeletedDir}
      mkdir -p -- "$kept"
      # A folder for each run, so a second run on a day keeps the first's copies.
      options+=(--backup "--backup-dir=$kept/$(date +%F_%H%M%S)")
    ''
    + ''
      status=0
      rsync "''${options[@]}" -- "$source" ${lib.escapeShellArg j.destination} || status=$?
      # 24: files vanished from the source during the run.
      ((status == 0 || status == 24)) || exit "$status"
    ''
    + lib.optionalString (j.keepDeletedDir != null) ''

      # By name: rsync gives the folders the times of the originals.
      cutoff=$(date -d "${toString j.keepDeletedDays} days ago" +%F_%H%M%S)
      for folder in "$kept"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]; do
        if [[ -d $folder && ''${folder##*/} < $cutoff ]]; then
          rm -rf -- "$folder"
        fi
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
