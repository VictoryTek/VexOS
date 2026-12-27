# NVIDIA GPU, proprietary driver. The `latest` branch is nixpkgs' stable
# driver with the open kernel modules, which need Turing or newer;
# `legacy_580` uses the closed modules for Maxwell, Pascal and Volta. Kernel
# modesetting is only for a display session, so a headless machine leaves it
# off.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos;
  packages = config.boot.kernelPackages.nvidiaPackages;
  latest = cfg.nvidia.branch == "latest";
in
{
  config = lib.mkIf (cfg.gpu == "nvidia") {
    # The driver is unfree: selecting an NVIDIA GPU allows it and its tools,
    # and no others. The list merges with what other modules allow; a predicate
    # would replace theirs.
    nixpkgs.config.allowUnfreePackages = [
      "nvidia-x11"
      "nvidia-kernel-modules"
      "nvidia-settings"
      "nvidia-persistenced"
    ];

    services.xserver.videoDrivers = [ "nvidia" ];

    hardware.nvidia = {
      open = latest;
      modesetting.enable = cfg.display;
      package = if latest then packages.stable else packages.legacy_580;
    };

    # VA-API through NVDEC (needs kernel modesetting, so a display); GPUs
    # without NVDEC fall back to software decoding.
    hardware.graphics.extraPackages = lib.optional cfg.display pkgs.nvidia-vaapi-driver;
  };
}
