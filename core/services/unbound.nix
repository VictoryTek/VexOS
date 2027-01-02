# Unbound, a recursive DNS resolver (docs/adr/0038-dns-and-ad-blocking.md).
# tests/vm/services.nix runs it.
{ config, lib, ... }:
let
  port = 5335;
in
{
  config = lib.mkIf config.vexos.services.unbound.enable {
    # The directory holds the DNSSEC root key and nothing of the user's.
    programs.vexosBackup.services.unbound = {
      paths = [ "/var/lib/unbound" ];
      units = [ "unbound.service" ];
      required = [ "/var/lib/unbound/root.key" ];
      reown = true;
    };

    services.unbound = {
      enable = true;
      # It would name 127.0.0.1 as this machine's DNS server, where port 53 is
      # not Unbound's.
      resolveLocalQueries = false;
      settings.server = {
        inherit port;
        interface = [
          "0.0.0.0"
          "::"
        ];
        # An answer leaves from the address that was asked.
        interface-automatic = true;
        # Everyone else is refused: a resolver open to the internet is used to
        # flood others.
        access-control = map (range: "${range} allow") (import ./private-ranges.nix);
      };
    };

    networking.firewall.allowedTCPPorts = [ port ];
    networking.firewall.allowedUDPPorts = [ port ];
  };
}
