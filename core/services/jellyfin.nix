# Jellyfin, a media server (docs/adr/0017-service-catalog.md).
# tests/vm/services.nix runs it.
{ config, lib, ... }:
let
  inherit (config.vexos.services.jellyfin) mediaMounts;
  mounted = lib.filter (m: m != "/") (map (f: f.mountPoint) (lib.attrValues config.fileSystems));
  within = mount: path: lib.hasPrefix "${mount}/" "${path}/";
  # ZFS mounts its datasets itself, so a pool's directory is in no fileSystems.
  zfs = config.vexos.storage.zfs;
  poolMounts = lib.filter (m: lib.any (within m) mediaMounts) (
    lib.optionals zfs.enable (map (pool: "/${pool}") zfs.pools)
  );
  # A mistyped path is on no mount but `/`, and would order nothing.
  unmounted = lib.filter (p: !(lib.any (m: within m p) (mounted ++ poolMounts))) mediaMounts;
in
{
  config = lib.mkIf config.vexos.services.jellyfin.enable {
    assertions = [
      {
        assertion = unmounted == [ ];
        message = "vexos.services.jellyfin.mediaMounts has no declared mount for: ${lib.concatStringsSep ", " unmounted}.";
      }
    ];

    systemd.services.jellyfin = {
      # A pool that did not import leaves no mount unit to require, so the
      # start is refused instead.
      after = lib.optional (poolMounts != [ ]) "zfs-mount.service";
      # It fails when any dataset does not mount, such as one below the media.
      requires = lib.optional (poolMounts != [ ]) "zfs-mount.service";
      unitConfig = {
        RequiresMountsFor = mediaMounts;
        AssertPathIsMountPoint = poolMounts;
      };
    };

    programs.vexosBackup.services.jellyfin = {
      paths = [ "/var/lib/jellyfin" ];
      units = [ "jellyfin.service" ];
      required = [ "/var/lib/jellyfin/data/jellyfin.db" ];
      reown = true;
    };

    services.jellyfin.enable = true;

    # `render` and `video` open the GPU for transcoding; NVIDIA's devices are
    # open to everyone. A NAS share's gid names `media`, or the group that
    # already owns it (core/storage-remote.nix). Jellyfin joins `media` and
    # `users`, not another service's group.
    users.users.jellyfin.extraGroups = [
      "render"
      "video"
    ]
    ++ lib.optional (config.users.groups ? media) "media"
    ++ lib.optional (lib.any (r: r.gid == config.ids.gids.users) config.vexos.storage.remote) "users";

    # The web interface and the discovery the apps find the server with. The
    # NixOS module would also open HTTPS and DLNA, which Jellyfin serves neither.
    networking.firewall = {
      allowedTCPPorts = [ 8096 ];
      allowedUDPPorts = [ 7359 ];
    };
  };
}
