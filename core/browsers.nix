# Brave Origin (the default browser) and LibreWolf, each with the same
# preinstalled extensions (docs/adr/0026-desktop-packages-and-browsers.md).
# Both take their extensions from policies: installed once, and the user can
# disable or remove them afterwards.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  brave = pkgs.callPackage ../pkgs/brave-origin { };

  # id: Chrome Web Store ID; guid and slug: addons.mozilla.org identity.
  extensions = [
    {
      id = "nngceckbapebfimnlniiiahkandclblb";
      guid = "{446900e4-71c2-419f-a6a7-df9c091e268b}";
      slug = "bitwarden-password-manager";
    }
    {
      id = "cppjkneekbjaeellbfkmgnhonkkjfpdn";
      guid = "clearcache@michel.de.almeida";
      slug = "clearcache";
    }
    {
      id = "cmleijjdpceldbelpnpkddofmcmcaknm";
      guid = "{b3e677f4-1150-4387-8629-da738260a48e}";
      slug = "smart-https-revived";
    }
    {
      id = "hipekcciheckooncpjeljhnekcoolahp";
      guid = "extension@tabliss.io";
      slug = "tabliss";
    }
  ];

  # Has no Chrome Web Store listing.
  firefoxOnly = [
    {
      guid = "twitch5@coolcmd";
      slug = "twitch_5";
    }
  ];

  mozillaDefault = value: {
    Value = value;
    Status = "default";
  };

  librewolf = pkgs.librewolf.override {
    extraPolicies = {
      ExtensionSettings = builtins.listToAttrs (
        map (ext: {
          name = ext.guid;
          value = {
            installation_mode = "normal_installed";
            install_url = "https://addons.mozilla.org/firefox/downloads/latest/${ext.slug}/latest.xpi";
          };
        }) (extensions ++ firefoxOnly)
      );
      Preferences = {
        "sidebar.revamp" = mozillaDefault true;
        "sidebar.verticalTabs" = mozillaDefault true;
        "sidebar.expandOnHover" = mozillaDefault true;
      };
    };
  };
in
{
  config = lib.mkIf config.vexos.display {
    environment.systemPackages = [
      brave
      librewolf
    ];

    environment.etc."brave/policies/managed/vexos.json".text = builtins.toJSON {
      ExtensionSettings = builtins.listToAttrs (
        map (ext: {
          name = ext.id;
          value = {
            installation_mode = "normal_installed";
            update_url = "https://clients2.google.com/service/update2/crx";
          };
        }) extensions
      );
    };

    xdg.mime.defaultApplications = lib.genAttrs [
      "x-scheme-handler/http"
      "x-scheme-handler/https"
      "x-scheme-handler/ftp"
      "x-scheme-handler/mailto"
      "text/html"
      "application/xhtml+xml"
    ] (_: "brave-origin.desktop");

    # A crash or a display-manager restart leaves Brave's profile lock behind,
    # pointing at the host name the machine had then. Brave takes a lock from
    # another host name for shared storage and exits without a window, so the
    # lock is removed when its host name differs and no Brave runs.
    systemd.user.services.vexos-brave-clear-stale-lock = {
      description = "Clear a stale cross-host Brave profile lock";
      after = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "vexos-brave-clear-stale-lock";
            runtimeInputs = with pkgs; [
              hostname
              procps
              coreutils
            ];
            text = ''
              host="$(hostname)"
              if pgrep -u "$UID" -x brave >/dev/null; then
                exit 0
              fi
              for profile in "$HOME/.config/BraveSoftware/Brave-Origin" "$HOME/.config/BraveSoftware/Brave-Browser"; do
                lock="$profile/SingletonLock"
                [ -L "$lock" ] || continue
                target="$(readlink "$lock")"
                lockhost="''${target%-*}"
                [ -n "$lockhost" ] && [ "$lockhost" != "$host" ] || continue
                rm -f "$profile/SingletonLock" "$profile/SingletonCookie" "$profile/SingletonSocket"
              done
            '';
          }
        );
      };
    };
  };
}
