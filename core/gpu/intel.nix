# Intel GPU: iHD VA-API, Quick Sync (oneVPL) and OpenCL (NEO), with GuC and
# HuC firmware for Quick Sync. With a display it also loads i915 in the
# initrd and enables the 32-bit drivers, with iHD, for Steam; a headless
# machine has no framebuffer to take over, so early loading would leave its
# console blank.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos;
in
{
  config = lib.mkIf (cfg.gpu == "intel") {
    boot.kernelParams = [ "i915.enable_guc=3" ];
    hardware.enableRedistributableFirmware = true;

    # Without this, VA-API can fall back to the legacy i965 driver.
    environment.sessionVariables.LIBVA_DRIVER_NAME = "iHD";

    hardware.graphics = {
      extraPackages = with pkgs; [
        intel-media-driver
        vpl-gpu-rt
        intel-compute-runtime
      ];
      # Not a plain bool: a headless machine leaves the option to other modules.
      enable32Bit = lib.mkIf cfg.display true;
      extraPackages32 = lib.optional cfg.display pkgs.pkgsi686Linux.intel-media-driver;
    };

    boot.initrd.kernelModules = lib.optional cfg.display "i915";
    environment.systemPackages = lib.optional cfg.display pkgs.intel-gpu-tools;
  };
}
