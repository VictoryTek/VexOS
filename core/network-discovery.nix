# SMB and NFS servers show up in the file manager's Network view
# (docs/adr/0022-network-settings.md). Only machines with a desktop session need it.
{ config, lib, ... }:
{
  config = lib.mkIf config.vexos.display {
    # Client only: the file manager's libsmbclient needs an smb.conf to list
    # workgroups and hosts; no server daemon runs.
    services.samba = {
      enable = true;
      nmbd.enable = false;
      # Cockpit's File Sharing turns the server on.
      smbd.enable = lib.mkDefault false;
      winbindd.enable = false;
      settings.global = {
        workgroup = "WORKGROUP";
        "server role" = "standalone";
        "load printers" = "no";
      };
    };

    # Announce this machine and let GVfs see hosts that advertise _smb._tcp and _nfs._tcp.
    services.avahi.settings.publish = {
      disable-publishing = false;
      disable-user-service-publishing = false;
      publish-addresses = true;
      publish-workstation = true;
      publish-domain = true;
    };

    # Windows and NAS hosts that announce over WS-Discovery. --no-host runs the
    # discovery client only, so nothing listens on TCP 5357.
    services.samba-wsdd = {
      enable = true;
      discovery = true;
      openFirewall = false;
      extraOptions = [ "--no-host" ];
    };
    networking.firewall.allowedUDPPorts = [ 3702 ];

    # libsmbclient broadcasts on UDP 137 and the answers come from other
    # addresses; the helper lets conntrack accept them.
    networking.firewall.extraCommands = ''
      iptables -t raw -C OUTPUT -p udp -m udp --dport 137 -j CT --helper netbios-ns 2>/dev/null ||
        iptables -t raw -A OUTPUT -p udp -m udp --dport 137 -j CT --helper netbios-ns
    '';
    networking.firewall.extraStopCommands = ''
      iptables -t raw -D OUTPUT -p udp -m udp --dport 137 -j CT --helper netbios-ns 2>/dev/null || true
    '';
  };
}
