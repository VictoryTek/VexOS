# `vexctl update` on an installed machine, from the last release to this
# checkout, then a boot of the result, a rollback and a boot of that
# (docs/adr/0009-ci-builds-and-tests.md, docs/releasing.md).
#
# Debug with .#checks.x86_64-linux.vm-upgrade.entries.updater.driverInteractive.
#
# Offline: both releases are directories on the machine, named like tags, and the
# test supplies the release list and the pin's prefix in place of GitHub's. The
# last release is locked with this checkout's flake.lock, and the candidate's
# system and vexctl are already in the store, so nothing is built or fetched.
# Everything else is the updater's own work.
{
  pkgs,
  vexos,
  previous,
  self,
  sops-nix,
  gliff,
  nix-flatpak,
  vextheater,
}:
let
  inherit (pkgs) lib;

  from = previous.pin.tag;
  to = "v999.0.0";

  oldState = removeAttrs (builtins.fromJSON (
    builtins.readFile "${previous.source}/tests/fixtures/desktop-qemu/vexos.json"
  )) [ "$schema" ];
  # What the candidate's migration makes of it.
  newState = oldState // {
    version = 2;
  };

  build =
    mkSystem: state:
    (mkSystem {
      hardware = ./installer-hardware.nix;
      inherit state;
      extraModules = [ ./update-local.nix ];
    }).config.system.build.toplevel;
  old = build previous.lib.mkVexosSystem oldState;
  new = build vexos.mkVexosSystem newState;
  tool = self.packages.x86_64-linux.vexctl;

  flake = pkgs.writeText "flake.nix" (
    builtins.replaceStrings
      [ (builtins.head (builtins.match ".*inputs\\.vexos\\.url = \"([^\"]*)\";.*" template)) ]
      [ "path:/srv/releases/${from}" ]
      template
  );
  template = builtins.readFile ../../template/flake.nix;

  releases = pkgs.writeText "releases.json" (
    builtins.toJSON (
      map
        (tag: {
          tag_name = tag;
          draft = false;
          prerelease = false;
        })
        [
          from
          to
        ]
    )
  );

  # The flake inputs an evaluation of either release reads.
  inputs = pkgs.writeText "update-inputs" "${self} ${pkgs.path} ${sops-nix} ${gliff} ${nix-flatpak} ${vextheater} ${vextheater.inputs.flake-utils} ${vextheater.inputs.flake-utils.inputs.systems}";

  disko = import "${pkgs.disko}/share/disko/cli.nix" {
    inherit pkgs;
    mode = "destroy,format,mount";
    diskoFile = ../../profiles/desktop/disk-layout.nix;
    rootMountPoint = "/mnt";
    disk = "/dev/vda";
  };

  diskSize = 40 * 1024;
in
pkgs.testers.runNixOSTest {
  name = "vexos-update";

  nodes.installer = {
    virtualisation = {
      memorySize = 6144;
      cores = 4;
      useEFIBoot = true;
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
    };
    system.extraDependencies = [
      old
      new
      tool
      inputs
      pkgs.stdenv
      disko
    ];
  };

  nodes.target = {
    virtualisation = {
      diskImage = "./target.qcow2";
      inherit diskSize;
      memorySize = 6144;
      cores = 4;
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

    os.makedirs("vm-state-installer", exist_ok=True)
    subprocess.check_call(
        ["${pkgs.qemu-utils}/bin/qemu-img", "create", "-f", "qcow2",
         "vm-state-installer/target.qcow2", "${toString diskSize}M"]
    )

    with subtest("a machine is installed on the last release"):
        installer.start()
        installer.wait_for_unit("multi-user.target")
        installer.succeed("udevadm settle")
        installer.succeed("${disko}/bin/disko-destroy-format-mount --yes-wipe-all-disks >&2")
        installer.succeed("nixos-install --root /mnt --system ${old} --no-root-passwd --no-channel-copy >&2")
        # The candidate, its updater and every input, as a cache would hold them.
        installer.succeed("nix copy --no-check-sigs --to /mnt ${new} ${tool} ${inputs} ${pkgs.stdenv} >&2")
        installer.succeed(
            "mkdir -p /mnt/etc/nixos /mnt/srv/releases",
            "cp ${flake} /mnt/etc/nixos/flake.nix",
            "cp ${./installer-hardware.nix} /mnt/etc/nixos/hardware-configuration.nix",
            "cp ${./update-local.nix} /mnt/etc/nixos/local.nix",
            "cp ${./installer-local.nix} /mnt/etc/nixos/installer-local.nix",
            "cp ${./role-defaults.nix} /mnt/etc/nixos/role-defaults.nix",
            "cp ${pkgs.writeText "vexos.json" (builtins.toJSON oldState)} /mnt/etc/nixos/vexos.json",
            "cp ${releases} /mnt/srv/releases.json",
            "cp -r ${previous.source} /mnt/srv/releases/${from}",
            "cp -r ${self} /mnt/srv/releases/${to}",
            "chmod -R u+w /mnt/srv /mnt/etc/nixos",
            "cp ${self}/flake.lock /mnt/srv/releases/${from}/flake.lock",
        )
        installer.shutdown()

    os.makedirs("vm-state-target", exist_ok=True)
    os.symlink(os.path.abspath("vm-state-installer/target.qcow2"), "vm-state-target/target.qcow2")

    FILES = "/etc/nixos/flake.nix /etc/nixos/flake.lock /etc/nixos/vexos.json"

    def booted():
        return target.succeed("readlink -f /run/booted-system").strip()

    def state():
        return json.loads(target.succeed("cat /etc/nixos/vexos.json"))

    def reboot():
        target.shutdown()
        target.start()
        target.wait_for_unit("multi-user.target")

    def check_services():
        target.wait_for_unit("sshd.service")
        target.wait_for_open_port(22)
        target.wait_for_unit("display-manager.service")
        target.succeed("id ${oldState.user.name}")

    target.start()
    target.wait_for_unit("multi-user.target")

    with subtest("the last release is running"):
        assert booted() == "${old}", booted()
        target.succeed("nix flake lock /etc/nixos >&2")
        check_services()

    # The machine's own updater, once its release has one that takes these flags.
    probe, _ = target.execute("vexctl --release-flake x update --help")
    vexctl = "vexctl" if probe == 0 else "${tool}/bin/vexctl"
    update = (
        f"{vexctl} --release-flake path:/srv/releases/ "
        "--releases-from file:///srv/releases.json update"
    )

    with subtest("checking for an update changes nothing"):
        before = target.succeed(f"sha256sum {FILES}")
        target.succeed(f"{update} --check >&2")
        assert target.succeed(f"sha256sum {FILES}") == before
        target.fail("test -e /etc/nixos/.before-update")

    with subtest("the update migrates the state and installs the candidate"):
        target.succeed(f"{update} >&2")
        assert state() == json.loads('${builtins.toJSON newState}'), state()
        assert "${to}" in target.succeed("cat /etc/nixos/flake.nix")
        saved = json.loads(target.succeed("cat /etc/nixos/.before-update/vexos.json"))
        assert saved == json.loads('${builtins.toJSON oldState}'), saved
        assert target.succeed("readlink -f /nix/var/nix/profiles/system").strip() == "${new}"

    with subtest("the candidate boots, reads the state and serves"):
        reboot()
        assert booted() == "${new}", booted()
        check_services()
        target.succeed("vexctl status", "vexctl validate")

    with subtest("a rollback boots the last release"):
        # The last release has no tmpfs on /tmp, so this waits for the reboot.
        target.succeed("vexctl rollback >&2")
        running = target.succeed("readlink -f /run/current-system").strip()
        assert running == "${new}", running
        reboot()
        assert booted() == "${old}", booted()
        check_services()

    with subtest("the saved files put the last release's configuration back"):
        target.succeed("cp /etc/nixos/.before-update/* /etc/nixos/")
        assert state()["version"] == ${toString oldState.version}
        # The last release may have no vexctl of its own.
        target.succeed(f"{vexctl} rebuild >&2")
        assert target.succeed("readlink -f /run/current-system").strip() == "${old}"
  '';
}
