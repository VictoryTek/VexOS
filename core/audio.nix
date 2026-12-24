# PipeWire with low-latency tuning, ALSA/PulseAudio/JACK compatibility,
# realtime scheduling and Bluetooth codecs. Only on machines with a display
# (docs/adr/0023-gnome-desktop-baseline.md).
{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf config.vexos.display {
    security.rtkit.enable = true;

    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true; # 32-bit Wine and Proton audio
      pulse.enable = true;

      # Quantum 64 at 48 kHz is about 1.3 ms. Raise it to 128 or 256 if audio crackles.
      extraConfig.pipewire."92-low-latency".context.properties = {
        "default.clock.rate" = 48000;
        "default.clock.quantum" = 64;
        "default.clock.min-quantum" = 64;
        "default.clock.max-quantum" = 8192;
      };

      wireplumber.extraConfig."10-bluez"."monitor.bluez.properties" = {
        "bluez5.enable-sbc-xq" = true;
        "bluez5.enable-msbc" = true;
        "bluez5.enable-hw-volume" = true;
        "bluez5.codecs" = [
          "sbc"
          "sbc_xq"
          "aac"
          "ldac"
          "aptx"
          "aptx_hd"
        ];
        "bluez5.roles" = [
          "hsp_hs"
          "hsp_ag"
          "hfp_hf"
          "hfp_ag"
        ];
      };
    };

    # JACK clients run through pw-jack; the global LD_LIBRARY_PATH shim is deprecated.
    environment.systemPackages = [ pkgs.pipewire.jack ];

    users.users.${config.vexos.user.name}.extraGroups = [ "audio" ];
  };
}
