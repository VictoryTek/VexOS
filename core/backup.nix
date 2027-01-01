# Restic backups of the services' data (docs/adr/0029-restic-backups.md).
# vexctl does the work; this module says what to back up and when. Each service
# module registers its data here. Inert until backup.repository is set.
# tests/vm/recovery.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.backup;
  data = config.programs.vexosBackup.services;
  vexctl = (pkgs.callPackage ../vexctl/package.nix { }).package;

  enabled = lib.attrNames (lib.filterAttrs (_: s: s.enable) config.vexos.services);
  unregistered = lib.subtractLists (lib.attrNames data) enabled;

  strings = lib.types.listOf lib.types.str;

  # The declared mounts a service's data is on or holds: a disk that did not
  # mount leaves a directory the service may fill with new, empty data.
  mountsOf =
    paths:
    lib.filter (
      mount:
      mount != "/"
      && lib.any (p: lib.hasPrefix "${mount}/" "${p}/" || lib.hasPrefix "${p}/" "${mount}/") paths
    ) (map (f: f.mountPoint) (lib.attrValues config.fileSystems));
in
{
  options.programs.vexosBackup.services = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          paths = lib.mkOption {
            type = strings;
            description = "Directories holding the service's data.";
          };
          units = lib.mkOption {
            type = strings;
            description = "Units that write the data, stopped while it is read or replaced.";
          };
          required = lib.mkOption {
            type = strings;
            description = "Files that exist once the service has run; a backup without them is refused.";
          };
          apply = lib.mkOption {
            type = lib.types.listOf strings;
            default = [ ];
            description = "Commands run after a restore, for a server that keeps running and has to read the files again.";
          };
          reown = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Give restored files to the directory's owner on this machine, for a service whose user number differs between machines.";
          };
        };
      }
    );
    default = { };
    description = "What the backup holds, by service name. Each service module sets its own inside its enable guard.";
  };

  config = lib.mkMerge [
    # Not tied to backup.repository, so a service without a backup entry fails
    # on every machine that enables it.
    {
      assertions = [
        {
          assertion = unregistered == [ ];
          message = "No backup data is registered for: ${lib.concatStringsSep ", " unregistered}. Set programs.vexosBackup.services.<name> in the service's module.";
        }
      ];
    }
    (lib.mkIf (cfg.repository != null) {
      assertions = [
        {
          assertion = cfg.passwordFile != null;
          message = "vexos.backup.repository needs vexos.backup.passwordFile: a file on the machine holding the repository's password.";
        }
      ];

      environment.etc."vexos/backup.json".text = builtins.toJSON {
        inherit (cfg) repository passwordFile;
        services = lib.mapAttrs (_: s: s // { mounts = mountsOf s.paths; }) data;
      };

      # `vexctl backup` run by hand needs restic on PATH.
      environment.systemPackages = [ pkgs.restic ];

      programs.vex.fragments = [ ./backup.just ];

      # systemd only warns about a timer it cannot read, and backups would stop
      # without a notice.
      system.checks = lib.optional (cfg.schedule != null) (
        pkgs.runCommand "vexos-backup-schedule" { } ''
          ${config.systemd.package}/bin/systemd-analyze calendar ${lib.escapeShellArg cfg.schedule}
          touch $out
        ''
      );

      systemd.services.vexos-backup = {
        description = "Back up the services' data";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        onFailure = [ "notify-failure@%n.service" ];
        # A switch never restarts a backup half way.
        restartIfChanged = false;
        path = [
          pkgs.restic
          config.programs.ssh.package
          config.systemd.package
        ];
        environment.RESTIC_CACHE_DIR = "/var/cache/vexos-backup";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${vexctl}/bin/vexctl backup now";
          # Starts the services again if the run is killed with them stopped.
          ExecStopPost = "${vexctl}/bin/vexctl backup resume";
          CacheDirectory = "vexos-backup";
          CacheDirectoryMode = "0700";
        };
      };

      systemd.timers.vexos-backup = lib.mkIf (cfg.schedule != null) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.schedule;
          Persistent = true;
        };
      };
    })
  ];
}
