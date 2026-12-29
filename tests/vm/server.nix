# Server role on QEMU VMs, with a desktop session and without
# (docs/adr/0028-server-role.md).
{ pkgs, vexos }:
let
  image = import ./container-image.nix { inherit pkgs; };
  node = fixture: {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = (builtins.fromJSON (builtins.readFile ../fixtures/${fixture}/vexos.json)) // {
        locale = "de_DE.UTF-8";
        timeZone = "Europe/Berlin";
      };
    };
    virtualisation = {
      memorySize = 4096;
      cores = 2;
    };
  };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "vexos-server";

    nodeDefaults = ./role-defaults.nix;
    nodes.gui = node "server-gui";
    nodes.headless = {
      imports = [ (node "server-headless") ];
      # `optout` switches to this system.
      system.switch.enable = true;
    };

    # A server installed with auditd off, updated to the role default: the
    # update that turns it on without a reboot.
    nodes.optout = {
      imports = [ (node "server-headless") ];
      vexos.audit.enable = false;
      system.switch.enable = true;
      system.extraDependencies = [ nodes.headless.system.build.toplevel ];
    };

    testScript = ''
      ${builtins.readFile ./common.py}
      def check_audit(m):
          m.wait_for_unit("auditd.service")
          m.wait_for_unit("audit-rules-nixos.service")
          status = m.succeed("auditctl -s")
          assert "enabled 1" in status, status
          m.wait_until_succeeds("grep -q type= /var/log/audit/audit.log")
          conf = m.succeed("cat /etc/audit/auditd.conf")
          for line in ["max_log_file = 8", "num_logs = 5", "max_log_file_action = ROTATE"]:
              assert line in conf, conf

      start_all()
      gui.wait_for_unit("multi-user.target")
      headless.wait_for_unit("multi-user.target")

      kernel = "${pkgs.linuxPackages.kernel.version}"
      for m in [gui, headless]:
          with subtest(f"{m.name}: LTS kernel and fail2ban"):
              assert m.succeed("uname -r").strip().startswith(kernel)
              m.wait_for_unit("fail2ban.service")
              m.succeed("fail2ban-client status recidive")

          with subtest(f"{m.name}: auditd on by default, two weeks of generations"):
              check_audit(m)
              m.succeed("grep -q audit=1 /proc/cmdline")
              m.succeed("systemctl cat nix-gc.service | sed -n 's/^ExecStart=//p' | xargs grep -q -- '--delete-older-than 14d'")

      with subtest("opted out, then switched on by an update without a reboot"):
          optout.wait_for_unit("multi-user.target")
          optout.fail("systemctl cat auditd.service")
          optout.fail("grep -q audit=1 /proc/cmdline")
          optout.succeed("${nodes.headless.system.build.toplevel}/bin/switch-to-configuration test")
          optout.fail("grep -q audit=1 /proc/cmdline")
          check_audit(optout)
          failed = optout.succeed("systemctl --failed --no-legend")
          assert not failed.strip(), failed

      with subtest("display on: GNOME on GDM with the server accent and dock"):
          check_gnome(gui)
          check_security(gui)
          gui.succeed("systemctl cat display-manager.service | grep -q gdm")
          gui.succeed("systemctl cat flatpak-system-helper.service")
          gui.succeed("command -v gliff-server")
          gui.succeed("systemctl --global cat pipewire.service")
          gui.succeed("systemctl cat plymouth-start.service")
          assert "yellow" in gui.succeed("dconf read /org/gnome/desktop/interface/accent-color")
          assert "brave-origin.desktop" in gui.succeed("dconf read /org/gnome/shell/favorite-apps")
          gui.fail("grep -q ter-v32n /etc/vconsole.conf")

      with subtest("display off: no session, audio, Flatpak or gliff"):
          check_headless(headless)
          check_security(headless)
          check_containers(headless, "${image}")
          headless.fail("systemctl cat flatpak-system-helper.service")
          headless.fail("command -v gliff-server")
          headless.fail("systemctl --global cat pipewire.service")
          headless.fail("systemctl cat plymouth-start.service")
          headless.succeed("grep -q ter-v32n /etc/vconsole.conf")
    '';
  }
)
