# Flatpak, declared through nix-flatpak (docs/adr/0025-declarative-flatpak.md):
# Flathub, the default apps and the Craft bundles. Only a machine with a display
# gets any of it. An app no list ever named stays; one that leaves the list is
# uninstalled.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  craft = import ../pkgs/craft-apps { inherit (pkgs) lib fetchurl; };

  # Flathub apps on every display machine.
  defaultApps = [
    "com.bitwarden.desktop"
    "com.github.tchx84.Flatseal"
    "it.mijorus.gearlever"
    "io.github.flattool.Warehouse"
    "com.mattjakeman.ExtensionManager"
    "io.github.kolunmi.Bazaar"
    "org.pulseaudio.pavucontrol"
    "org.gnome.World.PikaBackup"
    "net.cozic.joplin_desktop"
    "org.gnome.TextEditor"
    "org.gnome.Loupe"
    "org.gnome.Calculator"
    "org.gnome.Calendar"
    "org.gnome.Papers"
    "org.gnome.Snapshot"
  ];

  # Craft apps installed from release bundles. The rest of pins.json is pinned
  # for the features that install them.
  bundled = with craft; [
    wordcraft
    gridcraft
    pdfcraft
    photocraft
  ];
in
{
  config = lib.mkIf (config.vexos.flatpak.enable && config.vexos.display) {
    services.flatpak = {
      enable = true;
      remotes = [
        {
          name = "flathub";
          location = "https://dl.flathub.org/repo/flathub.flatpakrepo";
        }
      ];
      packages =
        defaultApps
        ++ map (app: {
          inherit (app) appId;
          sha256 = app.hash;
          bundle = "${app.bundle}";
        }) bundled;
    };

    # The Flatpak copies replace the packaged ones: both would own one desktop ID.
    environment.gnome.excludePackages = with pkgs; [
      gnome-calculator
      gnome-calendar
      gnome-text-editor
      loupe
      papers
      snapshot
    ];

    programs.dconf.profiles.user.databases = [
      {
        settings = {
          "org/gnome/desktop/app-folders".folder-children = [
            "Office"
            "Graphics"
          ]
          ++ lib.optional config.vexos.development.enable "Development";
          "org/gnome/desktop/app-folders/folders/Office" = {
            name = "Office";
            apps = [
              "org.gnome.TextEditor.desktop"
              "org.gnome.Papers.desktop"
              "marktext.desktop"
              "net.cozic.joplin_desktop.desktop"
              "ai.storyteller.wordcraft.desktop"
              "ai.storyteller.gridcraft.desktop"
              "ai.storyteller.pdfcraft.desktop"
            ];
          };
          "org/gnome/desktop/app-folders/folders/Graphics" = {
            name = "Graphics";
            apps = [
              "ai.storyteller.photocraft.desktop"
            ]
            ++ lib.optionals config.vexos.print3d.enable [
              "org.blender.Blender.desktop"
              "com.orcaslicer.OrcaSlicer.desktop"
              "io.tangencylabs.solidcraft.desktop"
            ];
          };
        }
        // lib.optionalAttrs config.vexos.development.enable {
          "org/gnome/desktop/app-folders/folders/Development" = {
            name = "Development";
            apps = [
              "codium.desktop"
              "t3code.desktop"
              "chatgpt.desktop"
              "ai.opencode.desktop.desktop"
              "io.github.pol_rivero.github-desktop-plus.desktop"
              "ai.storyteller.craft-anything.desktop"
            ];
          };
        };
      }
    ];
  };
}
