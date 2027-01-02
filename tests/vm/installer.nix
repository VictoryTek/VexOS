# `vexos-install` on a live system with an empty disk, then a boot from that
# disk (docs/adr/0009-ci-builds-and-tests.md, docs/adr/0018-installer.md).
#
# Debug one role with .#checks.x86_64-linux.vm-installer.entries.<role>.driver
# or .driverInteractive (desktop, htpc or server).
#
# Offline: the installed system is the one this test builds ahead of time. The
# test supplies what the real installer would read from the machine and the
# network, and nothing else:
# - `nixos-generate-config` is replaced by a stub that writes
#   tests/vm/installer-hardware.nix (the UUIDs a real run writes cannot be known
#   when the system is built);
# - the wrapper flake points at this checkout instead of GitHub;
# - /etc/nixos/local.nix adds the test driver's backdoor to the installed system.
{
  pkgs,
  vexos,
  self,
  sops-nix,
  gliff,
  nix-flatpak,
  vextheater,
  vex-vpn,
  installer,
  role,
}:
let
  inherit (pkgs) lib;

  user = "tester";
  password = "secret";
  hash = lib.removeSuffix "\n" (
    builtins.readFile (
      pkgs.runCommand "installer-test-hash" { nativeBuildInputs = [ pkgs.mkpasswd ]; } ''
        mkpasswd -m sha-512 -S installtestsalt0 ${password} > $out
      ''
    )
  );

  # The answers, and the state file they produce.
  state = {
    version = 2;
    stateVersion = lib.trivial.release;
    hostName = "vexos-inst";
    inherit role;
    platform = "qemu";
    locale = "de_DE.UTF-8";
    timeZone = "Europe/Berlin";
    boot = {
      loader = "limine";
      firmware = "uefi";
    };
    ssh.passwordLogin = true;
    user.name = user;
  }
  // lib.optionalAttrs (role == "server") { display = false; };

  # The installed system, built here so the installer finds it in the store.
  installed = vexos.mkVexosSystem {
    hardware = ./installer-hardware.nix;
    inherit state;
    extraModules = [ ./installer-local.nix ];
  };

  # template/flake.nix with the input pointing at this checkout.
  template =
    let
      lines = lib.splitString "\n" (builtins.readFile ../../template/flake.nix);
      isInput = line: lib.hasInfix "inputs.vexos.url" line;
    in
    assert lib.any isInput lines;
    pkgs.writeText "flake.nix" (
      lib.concatStringsSep "\n" (
        map (line: if isInput line then ''inputs.vexos.url = "path:${self}";'' else line) lines
      )
    );

  generateConfig = pkgs.writeShellScriptBin "nixos-generate-config" ''
    root=/
    while [ $# -gt 0 ]; do
      case "$1" in
        --root) root=$2; shift ;;
      esac
      shift
    done
    mkdir -p "$root/etc/nixos"
    cp ${./installer-hardware.nix} "$root/etc/nixos/hardware-configuration.nix"
    chmod 644 "$root/etc/nixos/hardware-configuration.nix"
    cp ${./installer-local.nix} "$root/etc/nixos/local.nix"
    cp ${./role-defaults.nix} "$root/etc/nixos/role-defaults.nix"
    chmod 644 "$root/etc/nixos/local.nix"
  '';

  install = ''
    ${installer}/bin/vexos-install --mode iso --firmware uefi \
      --role ${role} ${lib.optionalString (role == "server") "--display no"} \
      --disk /dev/vda --hostname ${state.hostName} --user ${user} \
      --password-hash '${hash}' --locale ${state.locale} --timezone ${state.timeZone} \
      --platform qemu --ssh-password-login yes --yes
  '';

  # The scripts `disko` builds for the disk layout, built here because the
  # installer cannot build them offline. The arguments are the ones
  # `vexos-install` gives the disko command.
  diskoScript =
    mode:
    import "${pkgs.disko}/share/disko/cli.nix" {
      inherit pkgs mode;
      diskoFile = ../../profiles/${role}/disk-layout.nix;
      rootMountPoint = "/mnt";
      disk = "/dev/vda";
    };

  # The disk the installer writes and the target boots from.
  diskSize = 24 * 1024;

  # The installer only formats on installation media, which its squashfs store
  # identifies along with the installer variant.
  liveStore = pkgs.runCommand "live-store.squashfs" { nativeBuildInputs = [ pkgs.squashfsTools ]; } ''
    mkdir empty
    mksquashfs empty $out
  '';
in
pkgs.testers.runNixOSTest {
  name = "vexos-installer-${role}";

  nodes.installer =
    { config, ... }:
    {
      system.nixos.variant_id = "installer";
      virtualisation = {
        memorySize = 6144;
        cores = 4;
        useEFIBoot = true;
        # Root in memory, as on a live system; the only disk, /dev/vda, is
        # left empty for the install.
        diskImage = null;
        qemu.drives = [
          {
            name = "target";
            file = "target.qcow2";
          }
        ];
      };
      environment.systemPackages = [ pkgs.nixos-install-tools ];
      nix.settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        substituters = lib.mkOverride 50 [ ];
        # `nixos-install` builds into the new root and takes what it finds in
        # this store, the system itself included (it is marked as never
        # substituted).
        always-allow-substitutes = true;
        connect-timeout = 1;
      };
      # Everything `nix flake lock` and `nixos-install` read or copy.
      system.extraDependencies = [
        installed.config.system.build.toplevel
        pkgs.stdenv
        # The flake inputs `nix flake lock` and the evaluation read.
        (pkgs.writeText "installer-inputs" "${self} ${pkgs.path} ${sops-nix} ${gliff} ${nix-flatpak} ${vextheater} ${vextheater.inputs.flake-utils} ${vextheater.inputs.flake-utils.inputs.systems} ${vex-vpn} ${vex-vpn.inputs.crane}")
        (diskoScript "destroy,format,mount")
        (diskoScript "mount")
      ];
    };

  nodes.target = {
    virtualisation = {
      diskImage = "./target.qcow2";
      inherit diskSize;
      memorySize = 4096;
      cores = 2;
      useBootLoader = true;
      useEFIBoot = true;
      useDefaultFilesystems = false;
      efi.keepVariables = false;
      fileSystems."/" = {
        device = "/dev/disk/by-label/this-is-not-real-and-will-never-be-used";
        fsType = "ext4";
      };
    };
  };

  testScript = ''
    import json
    import os
    import subprocess

    ${builtins.readFile ./common.py}
    expected = json.loads('${builtins.toJSON state}')

    os.makedirs("vm-state-installer", exist_ok=True)
    subprocess.check_call(
        ["${pkgs.qemu-utils}/bin/qemu-img", "create", "-f", "qcow2",
         "vm-state-installer/target.qcow2", "${toString diskSize}M"]
    )

    installer.start()
    installer.wait_for_unit("multi-user.target")
    installer.succeed("udevadm settle")

    # Only the guest sees these bind mounts. Keep the packaged executable,
    # its PATH, NIX_PATH, layout selection and release flags intact.
    generator = "${pkgs.nixos-install-tools}/bin/nixos-generate-config"
    installer.succeed(f"mount --bind ${generateConfig}/bin/nixos-generate-config {generator}")
    installer.succeed("mount --bind ${template} ${../../template/flake.nix}")
    install = """${install}""".strip()

    with subtest("an installed system with its root in memory is not formatted"):
        assert "not a NixOS live ISO" in installer.fail(install + " 2>&1")
        installer.fail("blkid /dev/vda")

    installer.succeed("mount -o loop,ro ${liveStore} /nix/.ro-store")

    if expected["role"] == "server":
        with subtest("an interrupted install resumes without formatting again"):
            installer.succeed(install + " --stop-after-format")
            installer.succeed("echo kept > /mnt/marker && umount -R /mnt")
            installer.succeed(install)
            assert installer.succeed("cat /mnt/marker").strip() == "kept", "disk was formatted again"
    else:
        installer.succeed(install)

    with subtest("the files the installer wrote"):
        written = json.loads(installer.succeed("cat /mnt/etc/nixos/vexos.json"))
        assert written == expected, f"vexos.json differs: {written}"
        installer.succeed("test -s /mnt/etc/nixos/flake.lock")
        installer.succeed("test -s /mnt/etc/nixos/hardware-configuration.nix")
        installer.fail("test -e /mnt/etc/nixos/configuration.nix")
        installer.fail("grep -F '${hash}' /mnt/etc/nixos/vexos.json")
        installer.fail("test -e /mnt/etc/vexos-install-incomplete")

    with subtest("accounts on the new system"):
        shadow = installer.succeed("cat /mnt/etc/shadow")
        assert "${user}:${hash}:" in shadow, "the user's hash is not set"
        root_hash = installer.succeed("grep '^root:' /mnt/etc/shadow | cut -d: -f2").strip()
        assert root_hash.startswith("!") or root_hash == "*", f"root is not locked: {root_hash!r}"

    with subtest("the real nixos-generate-config describes the layout"):
        installer.succeed(f"umount {generator}")
        installer.succeed("nixos-generate-config --root /mnt --dir /tmp/generated")
        generated = installer.succeed("cat /tmp/generated/hardware-configuration.nix")
        for part in ["subvol=@home", "subvol=@nix", 'fsType = "vfat"']:
            assert part in generated, f"generated config lacks {part!r}"

    if expected["role"] == "server":
        with subtest("a finished install is not formatted again without --wipe"):
            installer.succeed("echo kept > /mnt/marker")
            assert "--wipe" in installer.fail(install + " 2>&1")
            installer.succeed("mkdir /persist && mount -o subvol=@home /dev/disk/by-partlabel/disk-main-root /persist")
            assert "in use" in installer.fail(install + " --wipe 2>&1")
            installer.succeed("umount /persist && mount -o subvol=@ /dev/disk/by-partlabel/disk-main-root /mnt")
            assert installer.succeed("cat /mnt/marker").strip() == "kept", "disk was formatted"

        with subtest("--wipe erases it, and the new attempt resumes to the end"):
            installer.succeed(f"mount --bind ${generateConfig}/bin/nixos-generate-config {generator}")
            installer.succeed(install + " --wipe --stop-after-format")
            installer.fail("test -e /mnt/marker")
            installer.succeed(install)

    installer.shutdown()

    # Each machine keeps its disk image in its own state directory; the
    # target boots the installer's.
    os.makedirs("vm-state-target", exist_ok=True)
    os.symlink(os.path.abspath("vm-state-installer/target.qcow2"), "vm-state-target/target.qcow2")

    target.start()
    target.wait_for_unit("multi-user.target")

    with subtest("the installed system boots with the answers applied"):
        assert "${user}:${hash}:" in target.succeed("cat /etc/shadow")
        assert target.succeed("hostname").strip() == "${state.hostName}"
        target.succeed("vexctl status")

    if expected["role"] == "server":
        with subtest("the headless answer took effect"):
            assert target.succeed("vexctl get display").strip() == "false"
            check_headless(target)
    elif expected["role"] == "htpc":
        check_htpc(target, "${user}")
    else:
        check_gnome(target)

    check_security(target, "${user}", password_login=True)
  '';
}
