# The gaming applications (docs/adr/0033-gaming.md); core/gaming-tuning.nix
# holds the kernel side. tests/vm/gaming.nix runs both.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.gaming;

  # On some hybrid-graphics laptops GNOME cannot import the buffers WowUp
  # allocates as a Wayland client, and it crashes at start; it runs on XWayland.
  wowup = pkgs.symlinkJoin {
    name = "wowup-cf";
    paths = [ pkgs.wowup-cf ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/wowup-cf --add-flags --ozone-platform=x11
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.vexos.display;
        message = "vexos.gaming.enable needs a display, and vexos.display is false.";
      }
    ];

    # These and no other unfree packages. The list merges with what the GPU and
    # the role allow.
    nixpkgs.config.allowUnfreePackages = [
      "steam"
      "steam-unwrapped"
      "wowup-cf"
      "curseforge"
      # The Xbox wireless dongle's firmware.
      "xone-dongle-firmware"
    ];

    # Steam brings the 32-bit graphics and audio drivers and the udev rules that
    # give the logged-in user the game controllers.
    programs.steam = {
      enable = true;
      remotePlay.openFirewall = true;
      gamescopeSession.enable = true;
      extraCompatPackages = [ pkgs.proton-ge-bin ];
      protontricks.enable = true;
    };

    # Without cap_sys_nice: a capability wrapper fails inside Steam's sandbox,
    # where games start gamescope.
    programs.gamescope.enable = true;

    programs.gamemode = {
      enable = true;
      settings = {
        general = {
          renice = 10;
          inhibit_screensaver = 1;
        };
        # Keeps games on the faster cores of 3D V-Cache and P/E-core CPUs.
        cpu.pin_cores = "yes";
      };
    };
    users.users.${config.vexos.user.name}.extraGroups = [ "gamemode" ];

    # Xbox controllers: the wireless dongle and Bluetooth. The dongle's driver
    # blacklists mt76x2u, which MediaTek MT7612U USB Wi-Fi uses: local.nix can
    # set this off.
    hardware.xone.enable = lib.mkDefault true;
    hardware.xpadneo.enable = true;

    hardware.graphics.extraPackages32 = with pkgs.pkgsi686Linux; [
      libva
      libva-vdpau-driver
    ];

    # Mesa keeps 1 GiB of compiled shaders by default.
    environment.variables.MESA_SHADER_CACHE_MAX_SIZE = "4G";

    environment.systemPackages = with pkgs; [
      umu-launcher
      mangohud
      wineWow64Packages.stagingFull
      ryubing
      retroarch-free
      wowup
      (callPackage ../pkgs/curseforge { })
      vulkan-tools
      mesa-demos
    ];

    # Flathub's Discord and Vesktop can share the screen where the nixpkgs
    # builds cannot, on some hybrid-graphics machines.
    services.flatpak.packages = lib.optionals config.vexos.flatpak.enable [
      "net.lutris.Lutris"
      "com.vysp3r.ProtonPlus"
      "org.prismlauncher.PrismLauncher"
      "dev.vencord.Vesktop"
      "com.discordapp.Discord"
    ];
  };
}
