# VexOS identity: distro name in os-release, Plymouth watermark, system logos,
# wallpapers and the GDM login logo. Assets live in core/branding/.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  assets = ./branding;

  logos = pkgs.runCommand "vexos-logos" { } ''
    mkdir -p $out/share/pixmaps
    p=$out/share/pixmaps
    cp ${assets}/pixmaps/vex.png $p/vex.png
    cp ${assets}/pixmaps/vex.png $p/distributor-logo.png
    cp ${assets}/pixmaps/system-logo-white.png $p/system-logo-white.png
    cp ${assets}/pixmaps/gdm-logo.png $p/vex-gdm-logo.png
    cp ${assets}/pixmaps/logo-small.png $p/vex-logo-small.png
    cp ${assets}/pixmaps/logo-sprite.png $p/vex-logo-sprite.png
    cp ${assets}/pixmaps/logo-sprite.svg $p/vex-logo-sprite.svg
    cp ${assets}/pixmaps/logo.png $p/vex-logo.png
    cp ${assets}/pixmaps/logo-med.png $p/vex-logo-med.png
    cp ${assets}/pixmaps/whitelogo-med.png $p/vex-whitelogo-med.png
    cp ${assets}/logos/background-logo.svg $p/vex-background-logo.svg
    cp ${assets}/logos/background-logo-dark.svg $p/vex-background-logo-dark.svg
  '';

  # os-release names the icon `vexos-logo`; GNOME Settings finds it in hicolor.
  icons = pkgs.runCommand "vexos-icons" { nativeBuildInputs = [ pkgs.gtk3 ]; } ''
    mkdir -p $out/share/icons/hicolor/scalable/apps
    cp ${assets}/pixmaps/logo-sprite.svg $out/share/icons/hicolor/scalable/apps/vexos-logo.svg
    for size in 16 24 32 48 64 72 96 128 256 512 1024; do
      dir=$out/share/icons/hicolor/''${size}x''${size}/apps
      mkdir -p "$dir"
      cp ${assets}/pixmaps/logo-sprite.png "$dir/vexos-logo.png"
    done
    cp ${pkgs.hicolor-icon-theme}/share/icons/hicolor/index.theme $out/share/icons/hicolor/index.theme
    gtk-update-icon-cache -f -t $out/share/icons/hicolor
  '';

  wallpapers = pkgs.runCommand "vexos-wallpapers" { } ''
    mkdir -p $out/share/backgrounds/vexos
    cp ${assets}/wallpapers/vex-bb-light.jxl ${assets}/wallpapers/vex-bb-dark.jxl $out/share/backgrounds/vexos/
  '';
in
{
  boot.plymouth = {
    enable = lib.mkDefault config.vexos.display;
    theme = lib.mkDefault "spinner";
    logo = assets + "/watermark.png";
  };

  system.nixos = {
    distroName = lib.mkDefault "VexOS";
    distroId = "vexos";
    vendorName = "VexOS";
    vendorId = "vexos";
    extraOSReleaseArgs = {
      LOGO = "vexos-logo";
      HOME_URL = "https://github.com/VictoryTek/VexOS";
      SUPPORT_URL = "https://github.com/VictoryTek/VexOS/issues";
      BUG_REPORT_URL = "https://github.com/VictoryTek/VexOS/issues";
      ANSI_COLOR = "1;35";
    };
  };

  # GDM reads its logo from a system dconf profile; the /etc path stays stable across rebuilds.
  environment.etc."vexos/gdm-logo.png".source = assets + "/pixmaps/gdm-logo.png";
  programs.dconf.profiles.gdm = lib.mkIf config.services.displayManager.gdm.enable {
    enableUserDb = lib.mkDefault false;
    databases = [ { settings."org/gnome/login-screen".logo = "/etc/vexos/gdm-logo.png"; } ];
  };

  environment.systemPackages = [
    logos
    icons
  ]
  ++ lib.optional config.vexos.display wallpapers;
}
