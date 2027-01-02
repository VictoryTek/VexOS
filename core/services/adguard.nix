# AdGuard Home, DNS ad blocking with a web interface
# (docs/adr/0038-dns-and-ad-blocking.md). tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  webPort = 3080;
  stateDir = "/var/lib/private/AdGuardHome";

  # Written once, before the first start: AdGuard Home without a user has no
  # login, and a configuration without a filter list blocks nothing. Both are
  # the user's to change afterwards. The password is made on the machine, so it
  # is in no store path.
  seed = pkgs.writeShellScript "adguard-seed" ''
    set -euo pipefail
    umask 077
    cd "$STATE_DIRECTORY"
    [ ! -e AdGuardHome.yaml ] || exit 0
    password=$(head -c 18 /dev/urandom | base64 | tr '+/' '-_')
    printf '%s\n' "$password" > initial-password
    hash=$(printf '%s' "$password" | ${lib.getExe pkgs.mkpasswd} -m bcrypt -s)
    ${lib.getExe pkgs.jq} -n --arg hash "$hash" '{
      schema_version: ${toString config.services.adguardhome.package.schema_version},
      users: [{ name: "admin", password: $hash }],
      # The default, 20 queries a second for a whole LAN, drops the rest. Only
      # private addresses are answered.
      dns: { ratelimit: 0 },
      filters: [{
        enabled: true,
        id: 1,
        name: "AdGuard DNS filter",
        url: "https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt"
      }]
    }' > AdGuardHome.yaml.seed
    mv AdGuardHome.yaml.seed AdGuardHome.yaml
  '';
in
{
  config = lib.mkIf config.vexos.services.adguard.enable {
    programs.vexosBackup.services.adguard = {
      paths = [ stateDir ];
      units = [ "adguardhome.service" ];
      required = [ "${stateDir}/AdGuardHome.yaml" ];
      reown = true;
    };

    services.adguardhome = {
      enable = true;
      # Applied over the configuration file at every start.
      settings = {
        http.address = "0.0.0.0:${toString webPort}";
        dns = {
          bind_hosts = [ "0.0.0.0" ];
          port = 53;
          upstream_dns =
            if config.vexos.services.unbound.enable then
              [ "127.0.0.1:5335" ]
            else
              [ "https://dns10.quad9.net/dns-query" ];
          bootstrap_dns = [
            "9.9.9.10"
            "149.112.112.10"
          ];
          # Everyone else gets no answer.
          allowed_clients = import ./private-ranges.nix;
        };
      };
    };

    systemd.services.adguardhome.preStart = lib.mkBefore "${seed}\n";

    networking.firewall.allowedTCPPorts = [
      53
      webPort
    ];
    networking.firewall.allowedUDPPorts = [ 53 ];
  };
}
