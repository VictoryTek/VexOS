# Frees port 53 for an ad blocker (docs/adr/0038-dns-and-ad-blocking.md):
# systemd-resolved stops listening on it, and programs that read resolv.conf
# ask the network's DNS servers themselves. This machine's resolver is still
# resolved, not the ad blocker. The DNS of container networks moves too.
{ config, lib, ... }:
let
  containerDnsPort = 5453;
in
{
  config = lib.mkIf config.vexos.services.adguard.enable {
    services.resolved.settings.Resolve.DNSStubListener = "no";
    # Over the stub's file, which the resolved module names.
    environment.etc."resolv.conf".source = lib.mkOverride 90 "/run/systemd/resolve/resolv.conf";
    # A reload keeps the listener, so a switch restarts resolved; and it has let
    # go of the port before the ad blocker asks for it.
    systemd.services.systemd-resolved.restartTriggers = [ "DNSStubListener=no" ];
    systemd.services.adguardhome.after = [ "systemd-resolved.service" ];

    # aardvark-dns would hold port 53 on the bridge of a container network.
    # Containers still ask port 53: netavark redirects them.
    virtualisation.containers.containersConf.settings.network.dns_bind_port = containerDnsPort;
    networking.firewall.interfaces."podman+" = {
      allowedUDPPorts = [ containerDnsPort ];
      allowedTCPPorts = [ containerDnsPort ];
    };
  };
}
