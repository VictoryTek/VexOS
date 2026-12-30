# NFS and CIFS shares from another machine, mounted where the state file says
# (docs/adr/0022-network-settings.md). Inert while the list is empty.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  shares = config.vexos.storage.remote;
  nfs = lib.filter (r: r.type == "nfs") shares;
  cifs = lib.filter (r: r.type == "cifs") shares;
  gids = lib.unique (lib.filter (g: g != null) (map (r: r.gid) shares));

  # NixOS keeps its static ids unique, so a gid it already uses goes to the group
  # that owns it, such as users (100). Read from config.ids: the declared groups
  # cannot name one of their own.
  group =
    gid: lib.findFirst (name: config.ids.gids.${name} == gid) "media" (lib.attrNames config.ids.gids);

  # Mount on first use; a NAS that is off or unreachable never blocks boot.
  lazy = [
    "_netdev"
    "nofail"
    "x-systemd.automount"
    "x-systemd.mount-timeout=30"
    "noatime"
  ];

  # The CIFS client fakes ownership from mount options; NFS gets it from the server.
  ownership =
    r:
    lib.optionals (r.uid != null || r.gid != null) (
      lib.optional (r.gid != null) "gid=${toString r.gid}"
      ++ lib.optional (r.uid != null) "uid=${toString r.uid}"
      ++ [
        "file_mode=0664"
        "dir_mode=0775"
      ]
    );

  mountOptions =
    r:
    if r.type == "nfs" then
      lazy
    else
      [
        "credentials=${r.credentialsFile}"
        "iocharset=utf8"
      ]
      ++ ownership r
      ++ lazy;
in
{
  # The recipes stay on every machine: attaching the first share is one of them.
  config = lib.mkMerge [
    { programs.vex.fragments = [ ./storage-remote.just ]; }
    (lib.mkIf (shares != [ ]) {
      assertions = [
        {
          # Every share's path is read, so the option's type checks it on NFS too.
          assertion = lib.all (r: r.credentialsFile != null || r.type != "cifs") shares;
          message = "Every vexos.storage.remote entry of type cifs needs credentialsFile: a file on the machine with username= and password= lines.";
        }
        {
          assertion = lib.all (r: r.type != "nfs" || lib.hasPrefix "/" r.export) shares;
          message = "An NFS export in vexos.storage.remote is an absolute path, such as /tank/media.";
        }
        {
          assertion = lib.all (r: r.type != "cifs" || !(lib.hasInfix "/" r.export)) shares;
          message = "A CIFS share in vexos.storage.remote is a name such as media, without slashes.";
        }
        {
          assertion = lib.length gids <= 1;
          message = "Every vexos.storage.remote entry that sets gid must use the same value; they share one local group.";
        }
        {
          assertion = lib.length (lib.unique (map (r: r.mountPoint) shares)) == lib.length shares;
          message = "Two vexos.storage.remote entries use the same mountPoint.";
        }
      ];

      users.groups = lib.listToAttrs (
        map (gid: {
          name = group gid;
          value = { inherit gid; };
        }) gids
      );

      boot.supportedFilesystems = lib.optional (nfs != [ ]) "nfs" ++ lib.optional (cifs != [ ]) "cifs";
      environment.systemPackages =
        lib.optional (nfs != [ ]) pkgs.nfs-utils ++ lib.optional (cifs != [ ]) pkgs.cifs-utils;

      fileSystems = lib.listToAttrs (
        map (r: {
          name = r.mountPoint;
          value = {
            device = if r.type == "nfs" then "${r.server}:${r.export}" else "//${r.server}/${r.export}";
            fsType = r.type;
            options = mountOptions r;
          };
        }) shares
      );
    })
  ];
}
