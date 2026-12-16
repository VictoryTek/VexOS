{ config, lib, ... }:
{
  config = lib.mkIf (config.vexos.platform == "metal") {
    hardware.enableRedistributableFirmware = true;
    hardware.cpu.amd.updateMicrocode = lib.mkDefault true;
    hardware.cpu.intel.updateMicrocode = lib.mkDefault true;
  };
}
