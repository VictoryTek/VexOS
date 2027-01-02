# HTPC media packages beyond core/packages.nix's, which has mpv: the full
# GStreamer codec set, Plex HTPC and libcec.
{ pkgs, ... }:
{
  # Plex HTPC is the one unfree package the role adds. The list merges with what
  # other modules allow; a predicate would replace theirs.
  nixpkgs.config.allowUnfreePackages = [ "plex-htpc" ];

  environment.systemPackages = with pkgs; [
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
