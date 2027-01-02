# Scrutiny, a web interface for the health of the disks
# (docs/adr/0017-service-catalog.md). tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = 8078;
  stateDir = "/var/lib/private/scrutiny";
  influxDir = "/var/lib/influxdb2";
  # A dash: the file is not there before the first start.
  influxEnv = "-${stateDir}/influxdb.env";

  # Scrutiny sets InfluxDB up at its first start, with a password and a token
  # that are the same on every install. Both are made on the machine instead. A
  # database that is there already was set up with other ones, which stay.
  seed = pkgs.writeShellScript "scrutiny-influxdb-secrets" ''
    set -euo pipefail
    umask 077
    cd "$STATE_DIRECTORY"
    [ ! -s influxdb.env ] && [ ! -e scrutiny.db ] || exit 0
    random() { ${pkgs.coreutils}/bin/head -c 32 /dev/urandom | ${pkgs.coreutils}/bin/base64 | ${pkgs.coreutils}/bin/tr '+/' '-_'; }
    printf 'SCRUTINY_WEB_INFLUXDB_INIT_PASSWORD=%s\nSCRUTINY_WEB_INFLUXDB_TOKEN=%s\n' "$(random)" "$(random)" > influxdb.env.new
    ${pkgs.coreutils}/bin/mv influxdb.env.new influxdb.env
  '';
in
{
  config = lib.mkIf config.vexos.services.scrutiny.enable {
    programs.vexosBackup.services.scrutiny = {
      paths = [
        stateDir
        influxDir
      ];
      units = [
        "scrutiny.service"
        "influxdb2.service"
      ];
      required = [
        "${stateDir}/scrutiny.db"
        "${influxDir}/influxd.bolt"
      ];
      reown = true;
    };

    # The module brings InfluxDB, the collector, its daily timer and smartd.
    services.scrutiny = {
      enable = true;
      openFirewall = true;
      settings.web.listen.port = port;
      settings.web.influxdb.host = "127.0.0.1";
    };

    # Only Scrutiny talks to it.
    services.influxdb2.settings = {
      http-bind-address = "127.0.0.1:8086";
      reporting-disabled = true;
    };

    # smartd ends on a machine with no disk that has SMART data, such as a
    # virtual one.
    services.smartd.extraOptions = [ "--quit=never" ];

    systemd.services.scrutiny = {
      requires = [ "influxdb2.service" ];
      serviceConfig = {
        ExecStartPre = "${seed}";
        # Read again before each command, so the first start has them.
        EnvironmentFile = influxEnv;
      };
    };

    # A backup stops Scrutiny, and the collector would then report a disk to
    # nobody and still succeed. Both timers are daily by default, so each waits
    # for the other. The module's `wants` would also start the stopped Scrutiny.
    systemd.services.scrutiny-collector = {
      wants = lib.mkForce [ ];
      # A disk that never answers would otherwise hold the backup back for good.
      serviceConfig.TimeoutStartSec = "12h";
      before = [ "vexos-backup.service" ];
      preStart = lib.mkBefore ''
        # A backup that was killed starts Scrutiny again while it is deactivating.
        while [[ "$(${config.systemd.package}/bin/systemctl is-active vexos-backup.service)" =~ ^(de)?activating$ ]]; do
          ${pkgs.coreutils}/bin/sleep 30
        done
      '';
    };
    # The first results, without waiting for the daily run.
    systemd.timers.scrutiny-collector.timerConfig.OnActiveSec = "1min";
  };
}
