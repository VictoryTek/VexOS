# Tools every machine gets, and the GUI packages and extras of a machine with a
# display (docs/adr/0026-desktop-packages-and-browsers.md).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # YouTube needs a JavaScript runtime. Node replaces nixpkgs' Deno: the package
  # fixes its path, and only Deno is enabled without the flag. mpv gets the same
  # build, so a machine holds one yt-dlp.
  yt-dlp = (pkgs.yt-dlp.override { jsRuntime = pkgs.nodejs-slim; }).overrideAttrs (old: {
    makeWrapperArgs = old.makeWrapperArgs ++ [
      "--add-flags"
      "--js-runtimes node"
    ];
  });
in
{
  config = lib.mkMerge [
    {
      environment.systemPackages = with pkgs; [
        just
        btop
        inxi
        pciutils
        git
        curl
        wget
        rsync
        # Terminfo database only: SSH sessions from a Ghostty client resolve
        # TERM=xterm-ghostty without the emulator installed.
        ghostty.terminfo
      ];
    }

    (lib.mkIf config.vexos.display {
      environment.systemPackages = with pkgs; [
        gparted
        # Formatters gparted calls for NTFS, FAT and exFAT.
        ntfs3g
        dosfstools
        exfatprogs
        jdk21
        localsend
        # The nixpkgs build, not Flathub's: that one's host-side helper cannot run on NixOS.
        mission-center
        (mpv.override { inherit yt-dlp; })
        yt-dlp

        gnome-boxes
        popsicle
        marktext
      ];
    })
  ];
}
