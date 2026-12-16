# Limine on UEFI and BIOS; GRUB as the BIOS-only fallback.
{ config, lib, ... }:
let
  cfg = config.vexos.boot;
  bios = cfg.firmware == "bios";
in
{
  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = bios -> cfg.device != null;
          message = "vexos.boot.device must name the boot disk when vexos.boot.firmware is bios.";
        }
        {
          assertion = cfg.loader == "grub" -> bios;
          message = "GRUB is only offered for BIOS machines; UEFI machines use Limine.";
        }
      ];
      boot.loader.efi.canTouchEfiVariables = !bios;
    }

    (lib.mkIf (cfg.loader == "limine") {
      boot.loader.limine = {
        enable = true;
        efiSupport = !bios;
        biosSupport = bios;
        biosDevice = lib.mkIf bios cfg.device;
        maxGenerations = 10;
      };
    })

    (lib.mkIf (cfg.loader == "grub") {
      boot.loader.grub = {
        enable = true;
        device = cfg.device;
        configurationLimit = 10;
      };
    })
  ];
}
