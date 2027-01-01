# Gaming on a QEMU desktop: the kernel tuning with its scheduler running, then
# the applications (docs/adr/0033-gaming.md).
{ pkgs, vexos }:
pkgs.testers.runNixOSTest {
  name = "vexos-gaming";

  # Steam and other gaming packages are unfree, so the system sets nixpkgs.config.
  node.pkgsReadOnly = false;

  nodeDefaults = ./role-defaults.nix;
  nodes.machine = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = (builtins.fromJSON (builtins.readFile ../fixtures/desktop-qemu/vexos.json)) // {
        gaming.enable = true;
      };
    };
    virtualisation = {
      memorySize = 4096;
      cores = 2;
    };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    with subtest("tuning: kernel parameters, memory areas and huge pages"):
        cmdline = machine.succeed("cat /proc/cmdline").split()
        assert {"preempt=full", "split_lock_detect=off"} <= set(cmdline), cmdline
        assert machine.succeed("sysctl -n vm.max_map_count").strip() == "2147483642"
        thp = "/sys/kernel/mm/transparent_hugepage"
        machine.succeed(f"grep -qF '[madvise]' {thp}/enabled")
        machine.succeed(f"grep -qF '[defer+madvise]' {thp}/defrag")
        assert machine.succeed("systemctl show -p ManagedOOMMemoryPressure --value user.slice").strip() == "kill"

    with subtest("tuning: the LAVD scheduler runs"):
        machine.wait_for_unit("scx_loader.service")
        machine.wait_until_succeeds("grep -qx enabled /sys/kernel/sched_ext/state", timeout=120)
        ops = machine.succeed("cat /sys/kernel/sched_ext/root/ops")
        assert ops.startswith("lavd"), ops

    with subtest("applications are installed and start"):
        for tool in ["steam", "steam-gamescope", "gamescope", "gamemoderun", "protontricks", "curseforge", "wowup-cf", "ryujinx"]:
            machine.succeed(f"command -v {tool}")
        for command in ["wine --version", "mangohud true", "umu-run --help", "retroarch --version"]:
            machine.succeed(f"su - vex -c '{command}'")
        for app in ["curseforge", "wowup-cf", "com.libretro.RetroArch", "steam"]:
            machine.succeed(f"test -e /run/current-system/sw/share/applications/{app}.desktop")

    with subtest("GameMode is ready for the user"):
        machine.succeed("id -nG vex | grep -qw gamemode")
        machine.succeed("test -e /etc/systemd/user/gamemoded.service")
        machine.succeed("grep -q pin_cores /etc/gamemode.ini")
        enabled = machine.succeed("DCONF_PROFILE=user dconf read /org/gnome/shell/enabled-extensions")
        assert "gamemodeshellextension@trsnaqe.com" in enabled, enabled

    with subtest("the Flathub apps are declared and the Steam ports open"):
        script = machine.succeed("systemctl cat flatpak-managed-install.service | sed -n 's/^ExecStart=//p'").strip()
        # The unit runs a script that names the list of apps.
        wanted = ["net.lutris.Lutris", "com.vysp3r.ProtonPlus", "org.prismlauncher.PrismLauncher", "dev.vencord.Vesktop", "com.discordapp.Discord"]
        closure = machine.succeed(f"nix-store -qR {script.split()[0]} | xargs -I@ grep -rhI -e Lutris -e vesktop -e Vesktop @ || true")
        for app in wanted:
            assert app in closure, f"{app} is not declared: {closure[:2000]}"
        machine.succeed("iptables -S | grep -- '-p udp' | grep -q 27036")

    with subtest("vex turns gaming on and off"):
        recipes = machine.succeed("vex --list")
        assert "gaming-enable" in recipes and "gaming-disable" in recipes, recipes
  '';
}
