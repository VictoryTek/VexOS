# HTPC remote input: the Fire TV remote's key map, and optionally HDMI-CEC and the
# gamepad Guide button, both pressing the home key through ydotool
# (docs/adr/0027-htpc-role.md).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.htpc;
  ydotool = lib.getExe pkgs.ydotool;
  ydotoolEnv.YDOTOOL_SOCKET = config.environment.variables.YDOTOOL_SOCKET;
  ydotoolGroup = config.programs.ydotool.group;

  # KEY_HOMEPAGE, the key theater.nix binds as the home key.
  homeKeyCode = "172";

  # HDMI-CEC remote to key presses: acts on the "User Control Pressed" frames
  # (opcode 0x44) that cec-client logs.
  cecBridge = pkgs.writeShellScript "vexos-htpc-cec" ''
    press() { ${ydotool} key "$1:1" "$1:0"; }
    # cec-client exits when stdin closes; keep it open.
    tail -f /dev/null | ${pkgs.libcec}/bin/cec-client -t p -o VexOS -d 8 |
      while IFS= read -r line; do
        case "$line" in
          *">> "?[0-9a-f]":44:00"*) press 28 ;;               # Select: Enter
          *">> "?[0-9a-f]":44:01"*) press 103 ;;              # Up
          *">> "?[0-9a-f]":44:02"*) press 108 ;;              # Down
          *">> "?[0-9a-f]":44:03"*) press 105 ;;              # Left
          *">> "?[0-9a-f]":44:04"*) press 106 ;;              # Right
          *">> "?[0-9a-f]":44:0d"*) press 14 ;;               # Exit/Back: Backspace
          *">> "?[0-9a-f]":44:09"*) press ${homeKeyCode} ;;   # Root menu: home key
        esac
      done
  '';

  # Gamepad Guide button to home key, one instance per joystick event device.
  guideBridge = pkgs.writeShellScript "vexos-htpc-guide" ''
    ${pkgs.evtest}/bin/evtest "/dev/input/$1" |
      while IFS= read -r line; do
        case "$line" in
          *"(BTN_MODE), value 1"*) ${ydotool} key ${homeKeyCode}:1 ${homeKeyCode}:0 ;;
        esac
      done
  '';
in
{
  # Amazon Fire TV remote (Bluetooth, "AR Keyboard"), matched by bus 0005, vendor
  # 0171, product 0427. Home already sends KEY_HOMEPAGE. The scancode is the HID
  # usage: page 0x0c (consumer) + usage 0xb4 gives c00b4, page 0x07 (keyboard) +
  # usage 0xf1 gives 700f1. Back sends KEY_BACK, which Brave treats as history
  # back and a single-page web app ignores; web apps and the launcher treat
  # Escape as Back, so Back becomes Escape.
  services.udev.extraHwdb = ''
    evdev:input:b0005v0171p0427*
     KEYBOARD_KEY_c00b4=left
     KEYBOARD_KEY_c00b3=right
     KEYBOARD_KEY_c0033=config
     KEYBOARD_KEY_c0002=leftmeta
     KEYBOARD_KEY_700f1=esc
  '';

  programs.ydotool.enable = cfg.cec.enable || cfg.gamepadHomeButton;

  systemd.services.vexos-htpc-cec = lib.mkIf cfg.cec.enable {
    description = "VexOS HTPC: HDMI-CEC remote to key presses";
    wantedBy = [ "multi-user.target" ];
    after = [ "ydotoold.service" ];
    requires = [ "ydotoold.service" ];
    path = [ pkgs.coreutils ];
    environment = ydotoolEnv;
    serviceConfig = {
      ExecStart = cecBridge;
      DynamicUser = true;
      SupplementaryGroups = [
        "dialout"
        ydotoolGroup
      ];
      Restart = "always";
      RestartSec = 5;
    };
  };

  services.udev.extraRules = lib.mkIf cfg.gamepadHomeButton ''
    ACTION=="add", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_JOYSTICK}=="1", TAG+="systemd", ENV{SYSTEMD_WANTS}+="vexos-htpc-guide@%k.service"
  '';

  systemd.services."vexos-htpc-guide@" = lib.mkIf cfg.gamepadHomeButton {
    description = "VexOS HTPC: gamepad Guide button to home key (%i)";
    bindsTo = [ "dev-input-%i.device" ];
    after = [
      "dev-input-%i.device"
      "ydotoold.service"
    ];
    requires = [ "ydotoold.service" ];
    environment = ydotoolEnv;
    serviceConfig = {
      ExecStart = "${guideBridge} %i";
      DynamicUser = true;
      SupplementaryGroups = [
        "input"
        ydotoolGroup
      ];
    };
  };
}
