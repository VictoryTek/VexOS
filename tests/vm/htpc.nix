# HTPC role on a QEMU VM: auto-login, the VexTheater launcher and its config,
# the home key, the Fire TV remote map, and the CEC bridge when the setting is on
# (docs/adr/0027-htpc-role.md).
{ pkgs, vexos }:
let
  node = fixture: {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = builtins.fromJSON (builtins.readFile ../fixtures/${fixture}/vexos.json);
    };
    virtualisation = {
      memorySize = 4096;
      cores = 2;
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "vexos-htpc";

  # The role sets nixpkgs.config (Plex HTPC is unfree).
  node.pkgsReadOnly = false;

  nodeDefaults = ./role-defaults.nix;
  nodes.machine = node "htpc-qemu";
  nodes.cec = node "htpc-cec";

  testScript = ''
    ${builtins.readFile ./common.py}
    start_all()

    # Past 10s between the session and display registration, GDM's timed Plymouth
    # quit switches to the empty VT1 and puts a greeter there.
    with subtest("a shell slow to come up does not leave the greeter in front"):
        late = machine.succeed("""timeout 300 sh -c '
            until journalctl -b | grep -q "Registering session with GDM"; do sleep 0.2; done
            pkill -STOP -u vex -f gnome-shell
            journalctl -b | grep "Registering display with GDM" || true
            sleep 15
            pkill -CONT -u vex -f gnome-shell
        '""")
        assert not late, f"gnome-shell was paused too late to test anything: {late}"
        machine.wait_for_unit("multi-user.target")
        machine.wait_until_succeeds("journalctl -b | grep -q 'Registering display with GDM'")
        machine.sleep(10)
        sessions = machine.succeed("loginctl list-sessions --no-legend")
        assert "gdm-greeter" not in sessions, sessions

    cec.wait_for_unit("multi-user.target")

    with subtest("the role runs the LTS kernel and logs the user in"):
        release = machine.succeed("uname -r").strip()
        assert release.startswith("${pkgs.linuxPackages.kernel.version}"), release
        check_htpc(machine, "vex")

    check_security(machine)

    with subtest("the launcher is installed with its config, the tiles and the Power submenu"):
        machine.succeed("command -v vextheater")
        machine.succeed("systemctl --global cat vextheater.service | grep -q 'StartLimitBurst=5'")
        machine.succeed("vextheater --check-config /etc/vextheater/config.json")
        config = machine.succeed("cat /etc/vextheater/config.json")
        for text in ["YouTube", "Apple TV", "Plex", "Twitch", "Desktop Mode", "Shutdown", "XF86HomePage"]:
            assert text in config, f"config.json lacks {text!r}"

    with subtest("the home key is a GNOME shortcut running vextheater --home"):
        keys = machine.succeed("dconf read /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings")
        assert "vextheater-home-f10" in keys, keys
        home = machine.succeed("dconf read /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/vextheater-home/binding")
        assert "XF86HomePage" in home, home
        machine.succeed("dconf read /org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/vextheater-home/command | grep -q -- '--home'")
        assert "orange" in machine.succeed("dconf read /org/gnome/desktop/interface/accent-color")

    with subtest("the desktop role's microphone controls are not here"):
        machine.fail("dconf read /org/gnome/settings-daemon/plugins/media-keys/mic-mute | grep -q backslash")
        dirs = machine.succeed("grep -ho 'XDG_DATA_DIRS=[^:\"]*' /etc/systemd/user/wireplumber.service.d/*.conf | cut -d= -f2").strip()
        machine.succeed(f"test -e {dirs}/wireplumber/wireplumber.conf.d")
        machine.fail(f"test -e {dirs}/wireplumber/scripts/vexos")

    with subtest("the Fire TV remote's Back button sends Escape"):
        keymap = machine.succeed("systemd-hwdb query evdev:input:b0005v0171p0427e0000")
        assert "KEYBOARD_KEY_700f1=esc" in keymap, keymap

    with subtest("media packages and the off-peak maintenance schedule"):
        for tool in ["mpv", "plex-htpc", "cec-client"]:
            machine.succeed(f"command -v {tool}")
        # A second mpv would bring nixpkgs' yt-dlp, and Deno with it.
        assert "deno" not in machine.succeed("nix-store -qR /run/current-system"), "deno is installed"
        machine.succeed("systemctl cat nix-gc.timer | grep -q 'Mon \\*-\\*-\\* 04:00:00'")
        machine.succeed("systemctl cat nix-gc.service | grep -q 'IOSchedulingClass=idle'")
        machine.succeed("systemctl cat fstrim.timer | grep -q 'RandomizedDelaySec=0'")
        machine.fail("systemctl cat cups.socket")
        machine.succeed("systemctl cat nix-optimise.timer | grep -q 'Mon \\*-\\*-\\* 04:30:00'")
        machine.succeed("systemctl cat fstrim.timer | grep -q 'Mon \\*-\\*-\\* 05:00:00'")
        machine.succeed("dconf read /org/gnome/software/download-updates | grep -qx false")

    with subtest("auditd stays off and generations are kept two weeks"):
        machine.fail("systemctl cat auditd.service")
        machine.succeed("systemctl cat nix-gc.service | sed -n 's/^ExecStart=//p' | xargs grep -q -- '--delete-older-than 14d'")

    with subtest("the CEC bridge runs only when the setting is on"):
        machine.fail("systemctl cat vexos-htpc-cec.service")
        machine.fail("systemctl cat ydotoold.service")
        cec.succeed("systemctl cat vexos-htpc-cec.service | grep -q 'cec'")
        cec.succeed("systemctl cat ydotoold.service")
        cec.succeed("grep -q vexos-htpc-guide /etc/udev/rules.d/99-local.rules")
        cec.succeed("systemctl cat vexos-htpc-guide@.service | grep -q 'ydotoold.service'")
  '';
}
