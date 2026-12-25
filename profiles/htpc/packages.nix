# HTPC media packages: mpv, the full GStreamer codec set, Plex HTPC and libcec.
{ lib, pkgs, ... }:
{
  # Plex HTPC is the one unfree package; nothing else is allowed.
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "plex-htpc";

  environment.systemPackages = with pkgs; [
    mpv
    plex-htpc
    libcec

    # Codecs for GNOME media apps, browsers and anything else on GStreamer.
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-bad
    gst_all_1.gst-plugins-ugly
    gst_all_1.gst-libav
  ];
}
