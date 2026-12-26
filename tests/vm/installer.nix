# `vexctl install` on a live system with an empty disk, then a boot from that
# disk (docs/adr/0009-ci-builds-and-tests.md, docs/adr/0018-installer.md).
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
  installer,
  installerTools,
  vexctl,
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
    role = "server";
    display = false;
    platform = "qemu";
    locale = "de_DE.UTF-8";
    timeZone = "Europe/Berlin";
    boot = {
      loader = "limine";
      firmware = "uefi";
    };
    ssh.passwordLogin = true;
    user.name = user;
  };

  # Runs the test driver's backdoor in the installed system, as /etc/nixos/local.nix.
  # The harness gives root an empty password; the test checks the real one.
  localModule =
    { lib, modulesPath, ... }:
    {
      imports = [
        "${modulesPath}/testing/test-instrumentation.nix"
        "${modulesPath}/profiles/qemu-guest.nix"
      ];
      users.users.root.hashedPasswordFile = lib.mkOverride 100 null;
      # The test machine keeps no firmware variables between boots, so the boot
      # loader goes to the fallback path instead.
      boot.loader.efi.canTouchEfiVariables = lib.mkOverride 50 false;
      boot.loader.limine.efiInstallAsRemovable = true;
    };
  localNix = pkgs.writeText "local.nix" ''
    { lib, modulesPath, ... }:
    {
      imports = [
        "''${modulesPath}/testing/test-instrumentation.nix"
        "''${modulesPath}/profiles/qemu-guest.nix"
      ];
      users.users.root.hashedPasswordFile = lib.mkOverride 100 null;
      boot.loader.efi.canTouchEfiVariables = lib.mkOverride 50 false;
      boot.loader.limine.efiInstallAsRemovable = true;
    }
  '';

  # The installed system, built here so the installer finds it in the store.
  installed = vexos.mkVexosSystem {
    hardware = ./installer-hardware.nix;
    inherit state;
    extraModules = [ localModule ];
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
    cp ${localNix} "$root/etc/nixos/local.nix"
    chmod 644 "$root/etc/nixos/local.nix"
  '';

  install = extra: ''
    NIX_PATH=nixpkgs=${pkgs.path} \
    PATH=${generateConfig}/bin:${lib.makeBinPath installerTools}:$PATH \
    ${vexctl}/bin/vexctl install --mode iso --firmware uefi \
      --profiles-dir "$(awk '$1 == "--profiles-dir" { print $2 }' ${installer}/bin/vexos-install)" \
      --template ${template} \
      --state-version ${lib.trivial.release} \
      --role server --display no --disk /dev/vda --hostname ${state.hostName} --user ${user} \
      --password-hash '${hash}' --locale ${state.locale} --timezone ${state.timeZone} \
      --platform qemu --ssh-password-login yes --yes ${extra}
  '';

  # The scripts `disko` builds for the disk layout, built here because the
  # installer cannot build them offline. The arguments are the ones
  # `vexctl install` gives the disko command.
  diskoScript =
    mode:
    import "${pkgs.disko}/share/disko/cli.nix" {
      inherit pkgs mode;
      diskoFile = ../../profiles/server/disk-layout.nix;
      rootMountPoint = "/mnt";
      disk = "/dev/vda";
    };

  # Both machines use the same disk file, so the installer's disk is the one
  # the installed system boots from.
  disk = {
    virtualisation.diskImage = "./target.qcow2";
    virtualisation.diskSize = 24 * 1024;
  };
in
pkgs.testers.runNixOSTest {
  name = "vexos-installer";

  nodes.installer =
    { config, ... }:
    {
      imports = [ disk ];
      virtualisation = {
        memorySize = 6144;
        cores = 4;
        useEFIBoot = true;
        # The installer's own system is on a small second disk; /dev/vda is
        # left empty for the install.
        emptyDiskImages = [ 4096 ];
        rootDevice = "/dev/vdb";
        fileSystems."/".autoFormat = true;
      };
      environment.systemPackages = [ vexctl ] ++ installerTools;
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
        (pkgs.writeText "installer-inputs" "${self} ${pkgs.path} ${sops-nix} ${gliff} ${nix-flatpak} ${vextheater} ${vextheater.inputs.flake-utils} ${vextheater.inputs.flake-utils.inputs.systems}")
        (diskoScript "destroy,format,mount")
        (diskoScript "mount")
      ];
    };

  nodes.target = {
    imports = [ disk ];
    virtualisation = {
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

    expected = json.loads('${builtins.toJSON state}')

    installer.start()
    installer.wait_for_unit("multi-user.target")
    installer.succeed("udevadm settle")

    with subtest("an interrupted install resumes without formatting again"):
        installer.succeed("""${install "--stop-after-format"}""")
        installer.succeed("echo kept > /mnt/marker && umount -R /mnt")
        installer.succeed("""${install ""}""")
        assert installer.succeed("cat /mnt/marker").strip() == "kept", "disk was formatted again"

    with subtest("the files the installer wrote"):
        written = json.loads(installer.succeed("cat /mnt/etc/nixos/vexos.json"))
        assert written == expected, f"vexos.json differs: {written}"
        installer.succeed("test -s /mnt/etc/nixos/flake.lock")
        installer.succeed("test -s /mnt/etc/nixos/hardware-configuration.nix")
        installer.fail("test -e /mnt/etc/nixos/configuration.nix")
        installer.fail("grep -F '${hash}' /mnt/etc/nixos/vexos.json")

    with subtest("accounts on the new system"):
        shadow = installer.succeed("cat /mnt/etc/shadow")
        assert "${user}:${hash}:" in shadow, "the user's hash is not set"
        root_hash = installer.succeed("grep '^root:' /mnt/etc/shadow | cut -d: -f2").strip()
        assert root_hash.startswith("!") or root_hash == "*", f"root is not locked: {root_hash!r}"

    with subtest("the real nixos-generate-config describes the layout"):
        installer.succeed("nixos-generate-config --root /mnt --dir /tmp/generated")
        generated = installer.succeed("cat /tmp/generated/hardware-configuration.nix")
        for part in ["subvol=@home", "subvol=@nix", 'fsType = "vfat"']:
            assert part in generated, f"generated config lacks {part!r}"

    installer.shutdown()

    # Each machine keeps its disk image in its own state directory; the
    # target boots the installer's.
    os.makedirs("vm-state-target", exist_ok=True)
    os.symlink(os.path.abspath("vm-state-installer/target.qcow2"), "vm-state-target/target.qcow2")

    target.start()
    target.wait_for_unit("multi-user.target")

    with subtest("the installed system boots with the answers applied"):
        target.succeed("id ${user}")
        target.succeed("id -nG ${user} | grep -qw wheel")
        assert "${user}:${hash}:" in target.succeed("cat /etc/shadow")
        root_hash = target.succeed("getent shadow root | cut -d: -f2").strip()
        assert root_hash.startswith("!") or root_hash == "*", f"root is not locked: {root_hash!r}"
        assert "de_DE.UTF-8" in target.succeed("localectl status")
        assert "Europe/Berlin" in target.succeed("timedatectl show -p Timezone --value")
        target.wait_for_unit("sshd.service")
        sshd = target.succeed("sshd -T -f /etc/ssh/sshd_config").lower().splitlines()
        for setting in ["passwordauthentication yes", "permitrootlogin no"]:
            assert setting in sshd, f"sshd -T lacks {setting!r}"
        assert "${state.hostName}" in target.succeed("hostname")
        target.succeed("vexctl status")

    with subtest("the headless answer took effect: no desktop session"):
        assert target.succeed("vexctl get display").strip() == "false"
        target.fail("systemctl cat display-manager.service")
        target.fail("command -v gnome-shell")
  '';
}
