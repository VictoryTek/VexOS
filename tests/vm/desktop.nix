# Desktop role on a QEMU VM: boots to the GNOME login screen, and the security
# defaults hold on the running system (docs/adr/0007-no-personal-data-and-sops-secrets.md).
{ pkgs, vexos }:
let
  image = import ./container-image.nix { inherit pkgs; };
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

  nodeDefaults = ./role-defaults.nix;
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
  };

  # Same system with SSH password login switched on by the setting.
  nodes.sshpw = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = (builtins.fromJSON (builtins.readFile ../fixtures/desktop-qemu/vexos.json)) // {
        ssh.passwordLogin = true;
      };
    };
  };

  # A logged-in GNOME session with an emulated sound card that has a microphone.
  nodes.mic = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = builtins.fromJSON (builtins.readFile ../fixtures/desktop-qemu/vexos.json);
    };
    services.displayManager.autoLogin = {
      enable = true;
      user = "vex";
    };
    virtualisation = {
      memorySize = 4096;
      cores = 2;
      qemu.options = [
        "-audiodev none,id=snd0"
        "-device intel-hda"
        "-device hda-duplex,audiodev=snd0"
      ];
    };
  };

  # Static IP, NFS and CIFS shares, Tailscale off, from the state file.
  nodes.network = {
    imports = vexos.vexosModules networkArgs;
  };

  testScript = ''
    ${builtins.readFile ./common.py}
    machine.wait_for_unit("multi-user.target")
    check_gnome(machine)
    check_security(machine)
    check_containers(machine, "${image}")
    check_ssh(sshpw, password_login=True)

    with subtest("boot discovery runs on UEFI"):
        machine.wait_until_succeeds("systemctl show -p Result --value vexos-boot-discovery.service | grep -qx success")
        machine.succeed("systemctl is-active vexos-boot-discovery.path")
        machine.succeed("journalctl -u vexos-boot-discovery --no-pager | grep -q 'boot-discovery. done'")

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

    with subtest("yt-dlp finds its Node.js runtime without a development toolchain"):
        # No network here, and env -i leaves no PATH to find a runtime on. Without
        # a URL yt-dlp prints its debug header, then fails.
        header = machine.succeed("env -i /run/current-system/sw/bin/yt-dlp -v 2>&1 || true")
        assert "JS runtimes: node-${pkgs.nodejs-slim.version}" in header, header
        for tool in ["node", "npm", "deno", "cargo", "go"]:
            machine.fail(f"command -v {tool}")
        # mpv falls back to its own yt-dlp; it is the same one.
        assert "deno" not in machine.succeed("nix-store -qR /run/current-system"), "deno is still installed"

    with subtest("vex lists the core and the module recipes"):
        recipes = machine.succeed("vex --list")
        for name in ["status", "rebuild", "update", "update-all", "rollback", "rollforward", "clean", "set-hostname", "ssh", "reboot", "shutdown", "fragment-recipe", "print3d-enable", "print3d-disable"]:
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
        for name in ["appimage_type_1", "appimage_type_2"]:
            machine.succeed(f"grep -qx enabled /proc/sys/fs/binfmt_misc/{name}")
        machine.succeed("systemctl cat nix-gc.service | sed -n 's/^ExecStart=//p' | xargs grep -q -- '--delete-older-than 14d'")
        machine.succeed("systemctl cat nix-gc.service | grep -q 'journalctl --vacuum-time=14d'")
        machine.succeed("systemctl cat notify-failure@x.service | grep -q 'vexos-notify'")
        machine.succeed("systemctl cat nix-gc.service | grep -q notify-failure")
        machine.succeed("test -e /etc/vexos/gdm-logo.png && test -e /etc/dconf/profile/gdm")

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

    with subtest("gliff unlocks a locked screen only where SSH refuses passwords"):
        # What gliff-server inherits: the environment of a command run over SSH.
        for node, unlock, keepalive in [(machine, "unset", "15"), (sshpw, "0", "0")]:
            node.wait_for_unit("sshd.service")
            node.succeed("ssh-keygen -q -t ed25519 -N \"\" -f /root/probe")
            node.succeed("install -D -o vex -m 600 /root/probe.pub /home/vex/.ssh/authorized_keys")
            seen = node.succeed("ssh -n -o BatchMode=yes -i /root/probe -o StrictHostKeyChecking=accept-new vex@localhost 'printenv GLIFF_GNOME_UNLOCK || echo unset'").strip()
            assert seen == unlock, f"{node.name}: GLIFF_GNOME_UNLOCK is {seen!r}, want {unlock!r}"
            sshd = node.succeed("sshd -T -f /etc/ssh/sshd_config").lower().splitlines()
            assert f"clientaliveinterval {keepalive}" in sshd, f"{node.name}: {sshd}"

    with subtest("the microphone starts muted and Super+backslash toggles it once per press"):
        for other in [machine, sshpw, network]:
            other.shutdown()
        check_gnome(mic, "vex", "user")
        mic.wait_for_unit("wireplumber.service", user="vex")

        def as_user(command):
            return f"su vex -c 'XDG_RUNTIME_DIR=/run/user/$(id -u vex) {command}'"

        def volume(target="@DEFAULT_AUDIO_SOURCE@"):
            return as_user(f"wpctl get-volume {target}")

        def wait_muted(want, target="@DEFAULT_AUDIO_SOURCE@"):
            check = "grep -q MUTED" if want else "grep -qv MUTED"
            mic.wait_until_succeeds(f"{volume(target)} | {check}", timeout=60)
            # The state must hold, not merely pass through. A new input is held
            # muted for its first 5 s.
            mic.sleep(6)
            state = mic.succeed(volume(target))
            assert ("MUTED" in state) == want, f"{target}: {state}"

        wait_muted(True)
        # The shortcut is registered once the session's media keys are up.
        mic.wait_until_succeeds("pgrep -u vex -f gsd-media-keys", timeout=60)
        mic.sleep(10)
        mic.send_key("meta_l-backslash")
        wait_muted(False)
        mic.send_key("meta_l-backslash")
        wait_muted(True)
        # Held for 3 s, well past the autorepeat delay.
        mic.send_monitor_command("sendkey meta_l-backslash 3000")
        mic.sleep(3)
        wait_muted(False)

    with subtest("an input that reconnects keeps the user's unmute, a new session mutes it"):
        card = mic.succeed("basename $(dirname /sys/bus/pci/drivers/snd_hda_intel/0000:*/sound)").strip()
        unplug = f"echo 1 > /sys/bus/pci/devices/{card}/remove"
        replug = "echo 1 > /sys/bus/pci/rescan"
        mic.succeed(unplug)
        present = as_user("pw-cli ls Node") + " | grep -q alsa_input"
        mic.wait_until_fails(present, timeout=60)
        # GNOME learns of the removal a moment later.
        mic.sleep(3)
        mic.send_key("meta_l-backslash")
        mic.succeed("pgrep -u vex -f gsd-media-keys")
        mic.succeed(replug)
        mic.wait_until_succeeds(present, timeout=60)
        wait_muted(False)
        # The saved state is now unmuted.
        mic.succeed(as_user("systemctl --user restart wireplumber.service"))
        wait_muted(True)

    with subtest("a new graphical session mutes again while the audio session lives on"):
        mic.send_key("meta_l-backslash")
        wait_muted(False)
        mic.succeed(as_user("systemctl --user restart vexos-mute-inputs.service"))
        wait_muted(True)

    with subtest("an input that drops out before it is muted is still muted when it returns"):
        mic.send_key("meta_l-backslash")
        wait_muted(False)
        # The card leaves within the first second of the new hold.
        mic.succeed(as_user("systemctl --user restart vexos-mute-inputs.service") + f" && {unplug}")
        mic.wait_until_fails(present, timeout=60)
        mic.sleep(8)
        mic.succeed(replug)
        mic.wait_until_succeeds(present, timeout=60)
        wait_muted(True)

    with subtest("an input connected late starts muted, switching to it changes nothing"):
        mic.send_key("meta_l-backslash")
        wait_muted(False)
        first = mic.succeed(as_user("wpctl inspect @DEFAULT_AUDIO_SOURCE@") + " | sed -n \'1s/^id \\([0-9]*\\),.*/\\1/p\'").strip()
        mic.succeed(as_user(
            "pw-cli create-node adapter \"{ factory.name=support.null-audio-sink node.name=late-mic "
            "media.class=Audio/Source object.linger=1 audio.position=[FL FR] }\""
        ))
        late = mic.wait_until_succeeds(
            as_user("pw-cli info late-mic") + " | sed -n \'s/^[^0-9]*id: \\([0-9]*\\)$/\\1/p\'", timeout=30
        ).strip()
        wait_muted(True, late)
        wait_muted(False, first)
        mic.succeed(as_user(f"wpctl set-default {late}"))
        wait_muted(True)
        mic.succeed(as_user(f"wpctl set-default {first}"))
        wait_muted(False)
  '';
}
