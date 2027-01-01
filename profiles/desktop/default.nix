# Desktop role: GNOME on GDM, with microphone mute controls.
{ config, lib, ... }:
{
  imports = [
    ../../core
    ./gnome.nix
    ./microphone.nix
  ];

  vexos.kernel = lib.mkDefault "latest";

  assertions = [
    {
      assertion = config.vexos.display;
      message = "vexos.display is false, but the desktop role always runs a desktop session.";
    }
  ];
}
