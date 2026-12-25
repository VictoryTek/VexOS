# Theater mode: VexTheater, a full-screen, remote-friendly tile launcher, runs on
# top of the GNOME session as a systemd user service (docs/adr/0027-htpc-role.md).
#
# - Desktop mode is the launcher hidden (the Desktop Mode tile).
# - The home key closes the running app and brings the launcher back, from an app
#   or from desktop mode. It is a GNOME custom shortcut running `vextheater --home`.
# - The launcher is its own unit, so a failing launcher leaves plain GNOME, never a
#   black screen; five failures in a minute stop the restarts.
#
# The tiles become /etc/vextheater/config.json; the schema is VexTheater's README
# and src/config.rs, checked while building.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  vt = config.programs.vextheater;
  brave = pkgs.callPackage ../../pkgs/brave-origin { };
  braveExe = lib.getExe brave;
  flatpakOn = config.vexos.flatpak.enable;

  kora = "${pkgs.kora-icon-theme}/share/icons/kora/apps/scalable";

  # Plex HTPC has no fullscreen flag; it restores the window state saved in
  # plex.ini (Qt: visibility 5 / windowStates 4 is fullscreen, 4 / 2 maximized).
  # The tile sets fullscreen before the launch and resets to maximized when Plex
  # exits, so Plex started from the desktop is unaffected. Plex stays a child so
  # the SIGTERM VexTheater sends when closing an app is forwarded.
  plexTheaterLaunch = pkgs.writeShellScript "plex-htpc-theater" ''
    ini="''${XDG_DATA_HOME:-$HOME/.local/share}/plex/plex.ini"
    set_state() {
      [ -f "$ini" ] || return 0
      ${lib.getExe pkgs.gnused} -i "/^\[ui\]/,/^\[/{s/^visibility=.*/visibility=$1/;s/^windowStates=.*/windowStates=$2/}" "$ini"
    }
    set_state 5 4
    ${lib.getExe pkgs.plex-htpc} "$@" &
    pid=$!
    trap 'kill -TERM "$pid" 2>/dev/null' TERM INT
    wait "$pid"
    status=$?
    # A trapped signal ends the wait early while Plex is still shutting down.
    if [ "$status" -gt 128 ] && kill -0 "$pid" 2>/dev/null; then
      wait "$pid"
      status=$?
    fi
    set_state 4 2
    exit "$status"
  '';

  # kora has no Apple TV icon; fetched from the selfh.st collection at a pinned
  # commit. The SVG has no fill (black on the dark theme), so it gets a white one.
  appleTvIcon =
    let
      src = pkgs.fetchurl {
        url = "https://cdn.jsdelivr.net/gh/selfhst/icons@1d65d45a42e6323b54b8096967b1ea4b65321f97/svg/apple-tv.svg";
        hash = "sha256-dZDWA6ZEWj9Mc8AC4dhAnYmy7puz3EZINEP/xqZhkfM=";
      };
    in
    pkgs.runCommand "apple-tv-white.svg" { } ''
      sed 's/<path /<path fill="#fff" /g' ${src} > $out
      grep -q 'fill="#fff"' $out
    '';

  youtubeTvIcon = pkgs.fetchurl {
    url = "https://cdn.jsdelivr.net/gh/homarr-labs/dashboard-icons@d3b9234dd56f3af5862f06741f0dce101193b3df/svg/youtube-tv.svg";
    hash = "sha256-Bf8mTwOGkijP6KuZS8dPhO8V4SBUidYbBgSkX9F4sEU=";
  };

  # VacuumStream: a controller-first Twitch client (Electron, Flatpak), pinned to a
  # release asset. To update, bump version and hash together (the hash comes from
  # the release's SHA256SUMS, converted with `nix hash convert`).
  vacuumStream = rec {
    appId = "io.github.eliottness.VacuumStream";
    version = "0.2.1";
    bundle = pkgs.fetchurl {
      url = "https://github.com/eliottness/VacuumStream/releases/download/v${vacuumStream.version}/VacuumStream-${vacuumStream.version}-x86_64.flatpak";
      hash = "sha256-IRWESfdUjDwLDyiJhcqmjUHLsjja9D98QsAGKJFzx3M=";
    };
  };

  # GTK's image loaders may lack JPEG XL, so the wallpaper is converted at build time.
  wallpaper =
    pkgs.runCommand "vexos-htpc-theater-wallpaper.jpg" { nativeBuildInputs = [ pkgs.libjxl ]; }
      ''
        djxl ${../../core/branding/wallpapers/vex-bb-dark.jxl} $out --jpeg_quality=92
      '';

  # The Fire TV remote's Home button sends KEY_HOMEPAGE (evdev 172).
  homeKey = "XF86HomePage";
  extraHomeKeys = [ "F10" ];
  mediaKeys = "org/gnome/settings-daemon/plugins/media-keys";
  extraEntry = key: "${mediaKeys}/custom-keybindings/vextheater-home-${lib.toLower key}";

  # The smart-TV user agent makes youtube.com/tv serve its TV interface.
  smartTvUserAgent = "Mozilla/5.0 (Linux; Tizen 2.3; SmartHub; SMART-TV; SmartTV; U; Maple2012) AppleWebKit/538.1+ (KHTML, like Gecko) TV Safari/538.1+";

  slug = name: lib.toLower (lib.strings.sanitizeDerivationName name);

  # Brave rather than chromium: chromium has no Widevine, so DRM sites would not
  # play. Each web app has its own profile, so logins persist per site and a
  # running instance never swallows a different --user-agent. The first launch
  # seeds the profile with Brave's Widevine opt-in. A SingletonLock naming another
  # host (left by an unclean exit before a hostname change) makes Brave start with
  # no window, so it is removed first.
  mkWebApp =
    {
      name,
      icon,
      url,
      description,
      tvUserAgent ? false,
    }:
    {
      inherit name icon description;
      command = toString (
        pkgs.writeShellScript "vexos-htpc-webapp-${slug name}" ''
          dir="$HOME/.local/share/vexos-htpc/webapps/${slug name}"
          mkdir -p "$dir"
          lockhost="$(${pkgs.coreutils}/bin/readlink "$dir/SingletonLock" 2>/dev/null)" || lockhost=""
          lockhost="''${lockhost%-*}"
          if [ -n "$lockhost" ] && [ "$lockhost" != "$(${pkgs.hostname}/bin/hostname)" ]; then
            ${pkgs.coreutils}/bin/rm -f "$dir/SingletonLock" "$dir/SingletonCookie" "$dir/SingletonSocket"
          fi
          [ -e "$dir/Local State" ] || printf '%s\n' '{"brave":{"widevine_opted_in":true}}' > "$dir/Local State"
          exec ${braveExe} --kiosk --app=${lib.escapeShellArg url} --user-data-dir="$dir" ${lib.optionalString tvUserAgent "--user-agent=${lib.escapeShellArg smartTvUserAgent}"}
        ''
      );
    };

  tiles = [
    (mkWebApp {
      name = "YouTube";
      icon = "${kora}/youtube.svg";
      description = "YouTube TV interface, full screen";
      url = "https://www.youtube.com/tv";
      tvUserAgent = true;
    })
    (mkWebApp {
      name = "YouTube TV";
      icon = "${youtubeTvIcon}";
      description = "Live TV and DVR, full screen";
      url = "https://tv.youtube.com";
    })
    (mkWebApp {
      name = "Apple TV";
      icon = "${appleTvIcon}";
      description = "Apple TV+, full screen";
      url = "https://tv.apple.com";
    })
    {
      name = "Plex";
      icon = "${kora}/plex-htpc.svg";
      description = "Plex HTPC";
      command = "${plexTheaterLaunch}";
    }
  ]
  ++ lib.optional flatpakOn {
    name = "Twitch";
    icon = "${kora}/gnome-twitch.svg";
    description = "VacuumStream, made for the remote";
    flatpak = vacuumStream.appId;
  }
  ++ [
    {
      name = "Browser";
      icon = "${brave}/share/icons/hicolor/256x256/apps/brave-origin.png";
      description = "Brave, with address bar";
      command = "${braveExe} --start-maximized --user-data-dir=\"$HOME/.config/vexos-brave-browser\"";
    }
    {
      name = "Desktop Mode";
      icon = "${kora}/preferences-desktop-display.svg";
      description = "Show the GNOME desktop";
      builtin = "desktop-mode";
    }
    {
      name = "Power";
      icon = "system-shutdown-symbolic";
      description = "Shut down or restart";
      submenu = "Power";
    }
  ];
in
{
  programs.vextheater = {
    enable = true;
    autostart = true;
    settings = {
      title = "VexOS Theater";
      inherit homeKey;
      background = "${wallpaper}";
      inherit tiles;
      # No Sleep tile: core/nosleep.nix masks every sleep target.
      submenus.Power = [
        {
          name = "Shutdown";
          icon = "system-shutdown-symbolic";
          description = "Turn the HTPC off";
          builtin = "shutdown";
        }
        {
          name = "Restart";
          icon = "system-reboot-symbolic";
          description = "Restart the HTPC";
          builtin = "restart";
        }
      ];
    };
  };

  # A launcher that keeps crashing stops after five failures in a minute and
  # leaves the plain GNOME desktop, instead of flashing over it every two seconds.
  systemd.user.services.vextheater.unitConfig = {
    StartLimitIntervalSec = 60;
    StartLimitBurst = 5;
  };

  services.flatpak = lib.mkIf flatpakOn {
    packages = [
      {
        inherit (vacuumStream) appId;
        sha256 = vacuumStream.bundle.outputHash;
        bundle = "${vacuumStream.bundle}";
      }
    ];
    # VacuumStream opens a 1280x720 window unless it believes it runs in Steam Game
    # Mode, so both variables are set and the Twitch tile starts full screen. An
    # override rather than a command tile, so VexTheater still closes the app
    # through `flatpak kill`.
    overrides.${vacuumStream.appId}.Environment = {
      SteamOS = "1";
      SteamGamepadUI = "1";
    };
  };

  # A GNOME custom shortcut works over any app and from desktop mode, and key
  # presses from CEC and the gamepad reach it like a keyboard. gsd-media-keys keeps
  # one custom-keybindings list per dconf database, so the extra keys are entries
  # of the same list.
  programs.dconf.profiles.user.databases = [
    {
      settings = {
        ${mediaKeys}.custom-keybindings = [
          "/${mediaKeys}/custom-keybindings/vextheater-home/"
        ]
        ++ map (key: "/${extraEntry key}/") extraHomeKeys;
        "${mediaKeys}/custom-keybindings/vextheater-home" = {
          name = "VexTheater home";
          command = "${lib.getExe vt.package} --home";
          binding = homeKey;
        };
      }
      // lib.listToAttrs (
        map (
          key:
          lib.nameValuePair (extraEntry key) {
            name = "VexTheater home (${key})";
            command = "${lib.getExe vt.package} --home";
            binding = key;
          }
        ) extraHomeKeys
      );
    }
  ];
}
