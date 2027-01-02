# Pi-hole, DNS ad blocking with a web interface
# (docs/adr/0038-dns-and-ad-blocking.md). tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  webPort = 8053;
  stateDir = "/var/lib/pihole";
  passwordEnv = "${stateDir}/web-password.env";

  # Without a password the web interface has no login. It is made on the
  # machine, so it is in no store path.
  seed = pkgs.writeShellScript "pihole-password" ''
    set -euo pipefail
    umask 077
    [ ! -s ${passwordEnv} ] || exit 0
    password=$(${pkgs.coreutils}/bin/head -c 18 /dev/urandom | ${pkgs.coreutils}/bin/base64 | ${pkgs.coreutils}/bin/tr '+/' '-_')
    printf 'FTLCONF_webserver_api_password=%s\n' "$password" > ${passwordEnv}.new
    ${pkgs.coreutils}/bin/mv ${passwordEnv}.new ${passwordEnv}
  '';

  # `ip46tables` would name every range in both families.
  allowDns =
    range:
    let
      tables = if lib.hasInfix ":" range then "ip6tables" else "iptables";
    in
    ''
      ${tables} -A nixos-fw -p udp -s ${range} --dport 53 -j nixos-fw-accept
      ${tables} -A nixos-fw -p tcp -s ${range} --dport 53 -j nixos-fw-accept
    '';
in
{
  config = lib.mkIf config.vexos.services.pihole.enable {
    assertions = [
      {
        assertion = !config.vexos.services.adguard.enable;
        message = "vexos.services.pihole and vexos.services.adguard both serve DNS on port 53: enable one.";
      }
    ];

    programs.vexosBackup.services.pihole = {
      paths = [ stateDir ];
      units = [ "pihole-ftl.service" ];
      required = [ "${stateDir}/gravity.db" ];
      reown = true;
    };

    services.pihole-ftl = {
      enable = true;
      lists = lib.mkDefault [
        {
          url = "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts";
          description = "Steven Black's unified hosts list";
        }
      ];
      settings = {
        dns = {
          upstreams =
            if config.vexos.services.unbound.enable then
              [ "127.0.0.1#5335" ]
            else
              [
                "9.9.9.9"
                "149.112.112.112"
              ];
          # Every interface; the firewall says who reaches it.
          listeningMode = "ALL";
        };
        # The machine keeps its own time.
        ntp = {
          ipv4.active = false;
          ipv6.active = false;
          sync.active = false;
        };
      };
    };

    services.pihole-web = {
      enable = true;
      ports = [ webPort ];
    };

    systemd.services.pihole-ftl.serviceConfig = {
      ExecStartPre = "${seed}";
      # Read again before each command, so the first start has the password.
      EnvironmentFile = "${passwordEnv}";
    };
    # systemd refuses to start a unit whose environment file is not there.
    systemd.tmpfiles.rules = [ "f ${passwordEnv} 0600 pihole pihole -" ];

    # The refresh replaces gravity.db, so it stops with Pi-hole and does not
    # start without it, as while a backup reads or restores the data.
    systemd.services.pihole-ftl-setup = {
      partOf = [ "pihole-ftl.service" ];
      requisite = [ "pihole-ftl.service" ];
      after = [ "pihole-ftl.service" ];
    };

    # Pi-hole fetches its lists when it starts; a server runs for months.
    systemd.timers.pihole-ftl-setup = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "weekly";
        RandomizedDelaySec = "1h";
        Persistent = true;
      };
    };

    networking.firewall.allowedTCPPorts = [ webPort ];
    networking.firewall.extraCommands = lib.concatMapStrings allowDns (import ./private-ranges.nix);
  };
}
