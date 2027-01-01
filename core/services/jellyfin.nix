# Jellyfin, a media server (docs/adr/0017-service-catalog.md).
# tests/vm/services.nix runs it.
{ config, lib, ... }:
let
  inherit (config.vexos.services.jellyfin) mediaMounts;
  mounted = lib.filter (m: m != "/") (map (f: f.mountPoint) (lib.attrValues config.fileSystems));
  # A mistyped path is on no mount but `/`, and would order nothing.
  unmounted = lib.filter (p: !(lib.any (m: lib.hasPrefix "${m}/" "${p}/") mounted)) mediaMounts;
in
{
  config = lib.mkIf config.vexos.services.jellyfin.enable {
    assertions = [
      {
        assertion = unmounted == [ ];
        message = "vexos.services.jellyfin.mediaMounts has no declared mount for: ${lib.concatStringsSep ", " unmounted}.";
      }
    ];

    systemd.services.jellyfin.unitConfig.RequiresMountsFor = mediaMounts;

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
