# Uptime Kuma, monitoring and status pages (docs/adr/0017-service-catalog.md).
# tests/vm/services.nix runs it.
{ config, lib, ... }:
{
  config = lib.mkIf config.vexos.services.uptime-kuma.enable {
    programs.vexosBackup.services.uptime-kuma = {
      # /var/lib/uptime-kuma is a link to it (DynamicUser).
      paths = [ "/var/lib/private/uptime-kuma" ];
      units = [ "uptime-kuma.service" ];
      required = [ "/var/lib/private/uptime-kuma/kuma.db" ];
      reown = true;
    };

    # The NixOS module keeps the data in /var/lib/uptime-kuma and listens on
    # the machine only; an empty HOST is every address. Uptime Kuma logs an
    # error for "::".
    services.uptime-kuma = {
      enable = true;
      settings.HOST = "";
    };

    networking.firewall.allowedTCPPorts = [ 3001 ];
  };
}
