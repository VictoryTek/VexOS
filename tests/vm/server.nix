# Server role on QEMU VMs, with a desktop session and without
# (docs/adr/0028-server-role.md).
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
  name = "vexos-server";

  nodes.gui = node "server-qemu";
  nodes.headless = node "server-headless";

  testScript = ''
    start_all()
    gui.wait_for_unit("multi-user.target")
    headless.wait_for_unit("multi-user.target")

    kernel = "${pkgs.linuxPackages.kernel.version}"
    for m in [gui, headless]:
        with subtest(f"{m.name}: LTS kernel, SSH and fail2ban"):
            assert m.succeed("uname -r").strip().startswith(kernel)
            m.wait_for_unit("sshd.service")
            m.wait_for_unit("fail2ban.service")
            m.succeed("fail2ban-client status recidive")

    with subtest("display on: GNOME on GDM with the server accent and dock"):
        gui.wait_for_unit("display-manager.service")
        gui.succeed("systemctl cat display-manager.service | grep -q gdm")
        gui.succeed("command -v gnome-shell")
        gui.succeed("systemctl cat flatpak-system-helper.service")
        gui.succeed("command -v gliff-server")
        gui.succeed("systemctl --global cat pipewire.service")
        gui.succeed("systemctl cat plymouth-start.service")
        assert "yellow" in gui.succeed("dconf read /org/gnome/desktop/interface/accent-color")
        assert "brave-origin.desktop" in gui.succeed("dconf read /org/gnome/shell/favorite-apps")
        gui.fail("grep -q ter-v32n /etc/vconsole.conf")

    with subtest("display off: no session, audio, Flatpak or gliff"):
        headless.fail("systemctl cat display-manager.service")
        headless.fail("command -v gnome-shell")
        headless.fail("systemctl cat flatpak-system-helper.service")
        headless.fail("command -v gliff-server")
        headless.fail("systemctl --global cat pipewire.service")
        headless.fail("systemctl cat plymouth-start.service")
        headless.succeed("grep -q ter-v32n /etc/vconsole.conf")
  '';
}
