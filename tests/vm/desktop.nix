# Desktop role on a QEMU VM: boots to the GNOME login screen, and the security
# defaults hold on the running system (docs/adr/0007-no-personal-data-and-sops-secrets.md).
{ pkgs, vexos }:
let
  # Answers one POST and records the Authorization header and the body.
  fakeNtfy = pkgs.writeText "fake-ntfy.py" ''
    import http.server

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"])).decode()
            with open("/tmp/got", "w") as f:
                f.write(self.headers.get("Authorization", "none") + "|" + body)
            self.send_response(200)
            self.end_headers()

    http.server.HTTPServer(("127.0.0.1", 8765), Handler).handle_request()
  '';
  networkArgs = {
    hardware = ../stub-hardware.nix;
    state = (builtins.fromJSON (builtins.readFile ../fixtures/desktop-network/vexos.json)) // {
      platform = "qemu";
      tailscale.enable = false;
    };
  };
  # The test VM replaces fileSystems with its own, so the fstab the fixture builds
  # is read from an ordinary system.
  networkFstab = pkgs.writeText "network-fstab" (
    (vexos.mkVexosSystem networkArgs).config.environment.etc.fstab.text
  );
in
pkgs.testers.runNixOSTest {
  name = "vexos-desktop";

  nodes.machine = {
    imports = vexos.vexosModules {
      # The test VM supplies its own disks; the stub keeps evaluation happy
      # and is overridden by the VM's file systems.
      hardware = ../stub-hardware.nix;
      state = builtins.fromJSON (builtins.readFile ../fixtures/desktop-qemu/vexos.json);
    };
    # A module's recipes join the core ones (docs/adr/0016-vex-recipes.md).
    programs.vex.fragments = [ ../vex-fragment.just ];
    virtualisation = {
      memorySize = 4096;
      cores = 2;
    };
    # The test harness gives root an empty password for interactive debugging
    # (mkOverride 150 in nixos/modules/testing/test-instrumentation.nix).
    # Undo it so the test checks the root account VexOS actually ships.
    users.users.root.hashedPasswordFile = pkgs.lib.mkOverride 100 null;
  };

  # Same system with SSH password login switched on by the setting.
  nodes.sshpw =
    { config, ... }:
    {
      imports = vexos.vexosModules {
        hardware = ../stub-hardware.nix;
        state = (builtins.fromJSON (builtins.readFile ../fixtures/desktop-qemu/vexos.json)) // {
          ssh.passwordLogin = true;
        };
      };
      users.users.root.hashedPasswordFile = pkgs.lib.mkOverride 100 null;
      # A topic and token on this node: the token path of vexos-notify.
      vexos.notify = {
        ntfyUrl = "http://127.0.0.1:8765/topic";
        tokenFile = "${config.environment.etc."ntfy-token".source}";
      };
      environment.etc."ntfy-token".text = "secret123";
    };

  # Static IP, NFS and CIFS shares, Tailscale off, from the state file.
  nodes.network = {
    imports = vexos.vexosModules networkArgs;
    users.users.root.hashedPasswordFile = pkgs.lib.mkOverride 100 null;
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("display-manager.service")
    machine.wait_until_succeeds("pgrep -f gnome-shell")

    with subtest("primary user exists and can administer"):
        machine.succeed("id vex")
        machine.succeed("id -nG vex | grep -qw wheel")

    with subtest("root is locked and no account has an empty password"):
        root_hash = machine.succeed("getent shadow root | cut -d: -f2").strip()
        assert root_hash.startswith("!") or root_hash == "*", f"root is not locked: {root_hash!r}"
        machine.fail("getent shadow | awk -F: '$2 == \"\"' | grep .")

    with subtest("SSH allows keys only, never root"):
        machine.wait_for_unit("sshd.service")
        sshd = machine.succeed("sshd -T -f /etc/ssh/sshd_config").lower().splitlines()
        for setting in [
            "passwordauthentication no",
            "kbdinteractiveauthentication no",
            "permitrootlogin no",
            "permitemptypasswords no",
        ]:
            assert setting in sshd, f"sshd -T lacks {setting!r}; first lines: {sshd[:6]}"

    with subtest("vexos.ssh.passwordLogin turns password login on, root login stays off"):
        sshpw.wait_for_unit("sshd.service")
        sshd = sshpw.succeed("sshd -T -f /etc/ssh/sshd_config").lower().splitlines()
        for setting in ["passwordauthentication yes", "permitrootlogin no", "permitemptypasswords no"]:
            assert setting in sshd, f"sshd -T lacks {setting!r} with passwordLogin on"

    with subtest("locale and timezone come from the state file"):
        assert "de_DE.UTF-8" in machine.succeed("localectl status"), "locale not applied"
        assert "Europe/Berlin" in machine.succeed("timedatectl show -p Timezone --value"), "timezone not applied"

    with subtest("boot discovery runs on UEFI"):
        machine.wait_until_succeeds("systemctl show -p Result --value vexos-boot-discovery.service | grep -qx success")
        machine.succeed("systemctl is-active vexos-boot-discovery.path")
        machine.succeed("journalctl -u vexos-boot-discovery --no-pager | grep -q 'boot-discovery. done'")

    with subtest("no SSH keys are baked into the build"):
        machine.fail("test -s /root/.ssh/authorized_keys")
        machine.fail("find /etc/ssh/authorized_keys.d -type f -size +0 | grep .")

    with subtest("GNOME baseline: extensions, accent, dock"):
        enabled = machine.succeed("DCONF_PROFILE=user dconf read /org/gnome/shell/enabled-extensions")
        for uuid in ["appindicatorsupport@rgcjonas.gmail.com", "dash-to-dock@micxgx.gmail.com", "caffeine@patapon.info", "blur-my-shell@aunetx", "tiling-assistant@leleat-on-github", "tailscale-status@maxgallup.github.com"]:
            assert uuid in enabled, f"{uuid} not enabled: {enabled}"
        assert "'blue'" in machine.succeed("DCONF_PROFILE=user dconf read /org/gnome/desktop/interface/accent-color")
        assert "'LEFT'" in machine.succeed("DCONF_PROFILE=user dconf read /org/gnome/shell/extensions/dash-to-dock/dock-position")
        network.fail("DCONF_PROFILE=user dconf read /org/gnome/shell/enabled-extensions | grep -q tailscale-status")

    with subtest("audio, Bluetooth, printing and fonts"):
        machine.succeed("systemctl cat bluetooth.service")
        machine.succeed("systemctl is-enabled cups.socket")
        machine.succeed("systemctl cat rtkit-daemon.service")
        machine.succeed("grep -Rq 'default.clock.quantum.*64' /etc/pipewire/pipewire.conf.d/")
        machine.succeed("test -e /etc/systemd/user/wireplumber.service")
        machine.succeed("fc-match monospace | grep -qi 'FiraCode'")
        machine.succeed("id -nG vex | grep -qw audio")

    with subtest("packages, browsers and shell setup"):
        for tool in ["just", "btop", "rsync", "gparted", "mpv", "localsend_app", "brave-origin", "librewolf", "popsicle", "direnv"]:
            machine.succeed(f"command -v {tool}")
        machine.succeed("test -e /run/current-system/sw/share/applications/org.gnome.Boxes.desktop")
        policy = machine.succeed("cat /etc/brave/policies/managed/vexos.json")
        assert "nngceckbapebfimnlniiiahkandclblb" in policy and "normal_installed" in policy, policy
        machine.succeed("grep -rq smart-https-revived $(dirname $(readlink -f $(command -v librewolf)))/..")
        machine.succeed("grep -q 'x-scheme-handler/https=brave-origin.desktop' /etc/xdg/mimeapps.list")
        machine.succeed("test -e /etc/systemd/user/vexos-brave-clear-stale-lock.service")
        assert machine.succeed("bash -ic 'alias ll'").startswith("alias ll="), "ll alias missing"
        machine.succeed("git config --system init.defaultBranch | grep -qx main")
        assert "tss" in machine.succeed("bash -ic 'alias'"), "tailscale aliases missing"
        network.fail("bash -ic 'alias tss'")

    with subtest("vex lists the core and the module recipes"):
        recipes = machine.succeed("vex --list")
        for name in ["status", "rebuild", "update", "update-all", "rollback", "rollforward", "clean", "set-hostname", "ssh", "reboot", "shutdown", "fragment-recipe"]:
            assert name in recipes, f"vex --list lacks {name!r}: {recipes}"

    with subtest("vexctl reports the role and refuses to change the system as a plain user"):
        status = machine.succeed("vexctl --file ${../fixtures/desktop-qemu/vexos.json} --json status")
        assert '"role":"desktop"' in status.replace(" ", ""), status
        refusal = machine.fail("su vex -c 'vexctl rebuild' 2>&1")
        assert "run it as root" in refusal, refusal

    with subtest("performance tuning is applied"):
        assert machine.succeed("sysctl -n vm.swappiness").strip() == "10"
        assert machine.succeed("sysctl -n net.ipv4.tcp_congestion_control").strip() == "bbr"
        assert machine.succeed("sysctl -n fs.inotify.max_user_watches").strip() == "524288"
        machine.succeed("zramctl | grep -q lz4")
        machine.succeed("findmnt -n -o FSTYPE /tmp | grep -qx tmpfs")
        machine.fail("swapon --show=NAME --noheadings | grep -q /var/lib/swapfile")

    with subtest("suspend and hibernation are refused"):
        machine.fail("systemctl suspend")
        machine.fail("systemctl hibernate")

    with subtest("the role runs the latest kernel"):
        release = machine.succeed("uname -r").strip()
        assert release.startswith("${pkgs.linuxPackages_latest.kernel.version}"), release

    with subtest("AppArmor and fail2ban run, auditd stays off"):
        machine.succeed("systemctl is-active apparmor.service")
        machine.wait_for_unit("fail2ban.service")
        machine.succeed("fail2ban-client status | grep -q sshd")
        machine.fail("systemctl is-active auditd.service")

    with subtest("os-release carries the VexOS identity"):
        osrel = machine.succeed("cat /etc/os-release")
        for line in ['ID=vexos', 'NAME=VexOS', 'LOGO="vexos-logo"']:
            assert line in osrel, f"os-release lacks {line!r}: {osrel}"
        machine.succeed("test -f /run/current-system/sw/share/pixmaps/vex.png")
        machine.succeed("test -f /run/current-system/sw/share/backgrounds/vexos/vex-bb-dark.jxl")

    with subtest("vexos-notify does nothing without a topic, AppImages are handled"):
        machine.succeed("vexos-notify 'hello'")
        machine.succeed("command -v appimage-run")
        machine.succeed("systemctl cat nix-gc.service | sed -n 's/^ExecStart=//p' | xargs grep -q -- '--delete-older-than 14d'")
        machine.succeed("systemctl cat nix-gc.service | grep -q 'journalctl --vacuum-time=14d'")
        machine.succeed("systemctl cat notify-failure@x.service | grep -q 'vexos-notify'")
        machine.succeed("systemctl cat nix-gc.service | grep -q notify-failure")
        machine.succeed("test -e /etc/vexos/gdm-logo.png && test -e /etc/dconf/profile/gdm")

    with subtest("vexos-notify sends the token as a bearer header, not on the command line"):
        sshpw.succeed("systemd-run --unit=fake-ntfy ${pkgs.python3}/bin/python3 ${fakeNtfy}")
        sshpw.wait_until_succeeds("ss -Hltn | grep -q 8765")
        sshpw.succeed("vexos-notify 'unit failed'")
        sshpw.wait_until_succeeds("grep -qx 'Bearer secret123|unit failed' /tmp/got")

    with subtest("network services run and the firewall is up"):
        for unit in ["NetworkManager.service", "systemd-resolved.service", "avahi-daemon.service", "tailscaled.service", "firewall.service"]:
            machine.wait_for_unit(unit)
        machine.succeed("nmcli -t -f NAME connection show | grep -qx 'Wired Fallback'")
        machine.fail("nmcli -t -f NAME connection show | grep -qx 'Wired Static'")
        machine.succeed("resolvectl status | grep -m1 Protocols | grep -q -- '-mDNS'")
        machine.succeed("systemctl is-enabled tailscaled.service")
        machine.succeed("test -s /etc/samba/smb.conf")
        machine.succeed("systemctl is-active samba-wsdd.service")

    with subtest("vex lists the network and storage recipes, tailscale only when it runs"):
        recipes = machine.succeed("vex --list")
        for name in ["static-ip-set", "static-ip-remove", "setup-tailscale", "remote-storage-list", "remote-storage-attach-nfs", "remote-storage-attach-cifs", "remote-storage-detach"]:
            assert name in recipes, f"vex --list lacks {name!r}: {recipes}"
        network.wait_for_unit("multi-user.target")
        assert "setup-tailscale" not in network.succeed("vex --list")
        network.fail("systemctl is-active tailscaled.service")

    with subtest("the state file's static address and shares reach the system"):
        network.wait_for_unit("NetworkManager.service")
        network.wait_until_succeeds("test -e /run/NetworkManager/system-connections/wired-static.nmconnection")
        profile = network.succeed("cat /run/NetworkManager/system-connections/wired-static.nmconnection")
        for line in ["autoconnect-priority=10", "address1=192.168.1.10/24,192.168.1.1", "dns=192.168.1.1;1.1.1.1;"]:
            assert line in profile, f"static profile lacks {line!r}: {profile}"
        assert "interface-name" not in profile, profile
        network.wait_until_succeeds("nmcli -g IP4.ADDRESS connection show 'Wired Static' | grep -q '192.168.1.10/24'")
        fstab = open("${networkFstab}").read()
        assert "192.168.1.20:/tank/media /mnt/nas-media nfs" in fstab, fstab
        assert "//nas.local/backup /mnt/nas-backup cifs" in fstab, fstab
        assert "x-systemd.automount" in fstab and "nofail" in fstab, fstab
        assert "credentials=/var/lib/vexos/nas-credentials" in fstab, fstab
        network.succeed("getent group media | grep -q ':3000:'")

    with subtest("Flatpak is managed declaratively, with the Craft apps in app folders"):
        machine.succeed("command -v flatpak")
        machine.succeed("systemctl cat flatpak-managed-install.service")
        folders = machine.succeed("dconf read /org/gnome/desktop/app-folders/folders/Office/apps")
        assert "ai.storyteller.wordcraft.desktop" in folders, folders

    with subtest("gliff is installed"):
        machine.succeed("command -v gliff-server")

    with subtest("only SSH listens on TCP beyond loopback"):
        listening = machine.succeed(
            "ss -Hltn | awk '{print $4}' | grep -v -e '^127\\.' -e '^\\[::1\\]' | sed 's/.*://' | sort -u"
        ).split()
        assert listening == ["22"], f"unexpected listening TCP ports: {listening}"
  '';
}
