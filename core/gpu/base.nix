# Graphics base for every GPU family: Mesa, VA-API, VDPAU, Vulkan and codecs.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf (config.vexos.gpu != "none") {
    hardware.graphics = {
      enable = true;
      extraPackages = with pkgs; [
        libva
        libva-vdpau-driver
        libvdpau-va-gl
        mesa
      ];
    };

    environment.systemPackages = with pkgs; [
      ffmpeg-full
      libva-utils
      vulkan-loader
    ];
  };
}
