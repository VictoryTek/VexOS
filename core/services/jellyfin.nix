# Jellyfin, a media server (docs/adr/0017-service-catalog.md).
# tests/vm/services.nix runs it.
{ config, lib, ... }:
{
  config = lib.mkIf config.vexos.services.jellyfin.enable {
    services.jellyfin.enable = true;

    # `render` and `video` open the GPU for transcoding; NVIDIA's devices are
    # open to everyone. `media` is the group a NAS share gives write access to
    # (core/storage-remote.nix).
    users.users.jellyfin.extraGroups = [
      "render"
      "video"
    ]
    ++ lib.optional (config.users.groups ? media) "media";

    # The web interface and the discovery the apps find the server with. The
    # NixOS module would also open HTTPS and DLNA, which Jellyfin serves neither.
    networking.firewall = {
      allowedTCPPorts = [ 8096 ];
      allowedUDPPorts = [ 7359 ];
    };
  };
}
