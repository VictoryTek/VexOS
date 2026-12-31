# Cockpit, the web interface for administering the machine, with the Navigator,
# File Sharing and Identities plugins (docs/adr/0017-service-catalog.md). Its
# logins are the machine's own. tests/vm/services.nix runs it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.cockpit;
  webPort = 9090;
in
{
  config = lib.mkIf config.vexos.services.cockpit.enable {
    programs.vexosBackup.services.cockpit = {
      # SMB shares and passwords, and NFS exports: File Sharing keeps none in
      # /var/lib/cockpit.
      paths = [
        "/var/lib/samba"
        "/etc/exports.d"
      ];
      units = [ "samba-smbd.service" ];
      required = [ "/var/lib/samba/registry.tdb" ];
      apply = [
        [
          "${pkgs.nfs-utils}/bin/exportfs"
          "-ra"
        ]
      ];
    };

    services.cockpit = {
      enable = true;
      port = webPort;
      plugins = pkgs.callPackage ./plugins.nix { };
    };

    # The NixOS module always sets Origins to localhost, and Cockpit then
    # refuses the session of a browser on another machine. Without the setting it
    # accepts the address the browser used. Origins added here by local.nix,
    # for a proxy, keep the module's list.
    environment.etc."cockpit/cockpit.conf".source = lib.mkForce (
      (pkgs.formats.ini { }).generate "cockpit.conf" (
        cfg.settings
        // {
          WebService =
            if lib.length cfg.allowed-origins > 1 then
              cfg.settings.WebService
            else
              removeAttrs cfg.settings.WebService [ "Origins" ];
        }
      )
    );

    # File Sharing keeps SMB shares in Samba's registry and NFS exports in
    # /etc/exports.d, both written at run time.
    services.samba = {
      enable = true;
      smbd.enable = true;
      nmbd.enable = false;
      winbindd.enable = false;
      settings.global = {
        include = "registry";
        "server role" = "standalone";
        "smb ports" = 445;
      };
    };
    # File Sharing shows and restarts the server by the name Debian gives it.
    systemd.services.samba-smbd.aliases = [ "smbd.service" ];
    services.nfs.server.enable = true;
    # Only NFSv4 mounts from another machine: NFSv3 also needs mountd's ports,
    # which stay closed. Turning v3 off in nfsd would hang the stop of the server
    # (nfsdcld spins on its closed pipe), so it stays at its default. The kernel
    # checks an export's client list for both.
    systemd.tmpfiles.rules = [ "d /etc/exports.d 0755 root root -" ];
    # The NFS server unregisters from rpcbind as it stops, so it has to stop
    # first, or disabling Cockpit can hang for minutes while nfsdcld logs a
    # broken pipe in a tight loop. A switch stops units one by one in no set
    # order: the requirement makes the stop of rpcbind take the server with it.
    systemd.services.nfs-server = {
      requires = [ "rpcbind.service" ];
      after = [ "rpcbind.service" ];
      # nfsdcld spins the same way when the stop of the server closes its pipe
      # under it, so it ends first; starting the server starts it again. It stops
      # after the server in systemd's order, so the server's own stop ends it.
      serviceConfig.ExecStop = [
        ""
        "-${config.systemd.package}/bin/systemctl kill nfsdcld.service"
        "${pkgs.nfs-utils}/bin/rpc.nfsd 0"
      ];
    };
    # The start of an already running nfsdcld is dropped from a restart of the
    # server, so the restart has to take nfsdcld with it.
    systemd.services.nfsdcld.partOf = [ "nfs-server.service" ];

    networking.firewall.allowedTCPPorts = [
      webPort
      445
      2049
    ];
  };
}
