# Desktop role microphone controls: a mute shortcut, and inputs that start muted.
{ pkgs, ... }:
let
  name = "vexos/mute-new-inputs";
in
{
  # GNOME's own action: once per press however long the key is held, with an
  # on-screen indicator of the source's state. XF86AudioMicMute stays bound too.
  programs.dconf.profiles.user.databases = [
    {
      settings."org/gnome/settings-daemon/plugins/media-keys".mic-mute = [ "<Super>backslash" ];
    }
  ];

  # WirePlumber keeps running across a logout while anything else of the user's
  # does, such as an SSH login, so each graphical session asks it to mute again.
  systemd.user.services.vexos-mute-inputs = {
    description = "Mute audio inputs at the start of a graphical session";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [
      "graphical-session.target"
      "wireplumber.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # The value only has to differ from the last one.
    script = ''
      ${pkgs.pipewire}/bin/pw-metadata 0 vexos.mute-inputs "$(${pkgs.coreutils}/bin/date +%s%N)"
    '';
  };

  services.pipewire.wireplumber = {
    extraScripts."${name}.lua" = builtins.readFile ./mute-new-inputs.lua;
    # Written out, not through extraConfig: WirePlumber reads the quotes of a
    # JSON `requires` entry as part of the feature name.
    configPackages = [
      # Required, as WirePlumber loads an optional feature only when another wants it.
      (pkgs.writeTextDir "share/wireplumber/wireplumber.conf.d/90-vexos-mute-new-inputs.conf" ''
        wireplumber.components = [
          {
            name = ${name}.lua, type = script/lua
            provides = custom.vexos-mute-new-inputs
            requires = [ api.mixer, support.standard-event-source ]
          }
        ]
        wireplumber.profiles = {
          main = {
            custom.vexos-mute-new-inputs = required
          }
        }
      '')
    ];
  };
}
