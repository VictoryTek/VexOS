# Uptime Kuma, monitoring and status pages (docs/adr/0017-service-catalog.md).
# tests/vm/services.nix runs it.
{ config, lib, ... }:
{
  config = lib.mkIf config.vexos.services.uptime-kuma.enable {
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
