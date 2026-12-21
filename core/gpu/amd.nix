# AMD GPU: RADV Vulkan and the ROCm OpenCL runtime. With a display it also
# loads amdgpu in the initrd, for the right framebuffer from the first frame,
# and runs LACT; a headless machine has no framebuffer to take over, so early
# loading would leave its console blank.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos;
  rocm = pkgs.symlinkJoin {
    name = "rocm-combined";
    paths = with pkgs.rocmPackages; [
      rocblas
      hipblas
      clr
    ];
  };
in
{
  config = lib.mkIf (cfg.gpu == "amd") {
    environment.variables.AMD_VULKAN_ICD = "RADV";

    hardware.graphics.extraPackages = with pkgs.rocmPackages; [
      clr
      clr.icd
    ];

    # Many compute applications look for ROCm under /opt/rocm.
    systemd.tmpfiles.rules = [ "L+ /opt/rocm - - - - ${rocm}" ];

    boot.initrd.kernelModules = lib.optional cfg.display "amdgpu";
    services.lact.enable = cfg.display;
  };
}
