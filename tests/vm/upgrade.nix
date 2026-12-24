# The last release runs, then the system switches to the candidate on the same
# state file (docs/adr/0009-ci-builds-and-tests.md, docs/adr/0013-releases-and-fleet.md).
#
# Both systems are built here from the release's source (tests/vm/previous-release.json)
# and from this checkout; the VM has no network, so `vexctl update`'s lookup of
# a release and the flake input fetch are left to the vexctl tests. What this test
# covers is the part only a running system shows: switching a live
# system from the last release's configuration to the candidate's, and the
# services answering afterwards.
#
# Both systems are evaluated with this checkout's nixpkgs and sops-nix (a test
# harness node has one nixpkgs), so a nixpkgs bump between releases is not covered.
#
# The pin moves to the new release's tag after each release is tagged.
{
  pkgs,
  nixpkgs,
  sops-nix,
  vexos,
}:
let
  pin = builtins.fromJSON (builtins.readFile ./previous-release.json);
  previousSource = builtins.fetchTree {
    type = "github";
    owner = "VictoryTek";
    repo = "VexOS";
    inherit (pin) rev narHash;
  };
  previous = import "${previousSource}/lib" { inherit nixpkgs sops-nix; };

  # The state file of an installed machine at the last release, and what the
  # candidate's `vexctl migrate` makes of it. The test checks that the migration
  # gives exactly this, because the candidate is built from it.
  oldState = builtins.fromJSON (
    builtins.readFile "${previousSource}/tests/fixtures/desktop-qemu/vexos.json"
  );
  state = oldState // {
    version = 2;
  };
  oldStateFile = pkgs.writeText "vexos.json" (builtins.toJSON oldState);
  hardware = "${previousSource}/tests/stub-hardware.nix";

  common = {
    virtualisation = {
      memorySize = 4096;
      cores = 2;
    };
    # The test harness leaves switching out of its systems; this test activates the candidate (`test` leaves the boot loader alone).
    system.switch.enable = true;
    # The test harness gives root an empty password; the test checks the real one.
    users.users.root.hashedPasswordFile = pkgs.lib.mkOverride 100 null;
  };
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  {
    name = "vexos-upgrade";

    nodes.machine = {
      imports =
        previous.vexosModules {
          inherit hardware;
          state = oldState;
        }
        ++ [ common ];
      # The candidate must be in the VM's store to switch to it.
      system.extraDependencies = [ nodes.candidate.system.build.toplevel ];
    };

    # Never started: its system is what `machine` switches to.
    nodes.candidate = {
      imports = vexos.vexosModules { inherit hardware state; } ++ [ common ];
      # The VM has no network, so the Flatpak installer would fail the switch.
      systemd.services.flatpak-managed-install.enable = false;
    };

    testScript = ''
      import json

      machine.wait_for_unit("multi-user.target")
      machine.wait_for_unit("sshd.service")

      candidate = "${nodes.candidate.system.build.toplevel}"

      with subtest("the release is running"):
          machine.succeed("id ${state.user.name}")

      with subtest("the candidate's vexctl migrates the state file"):
          machine.succeed("mkdir -p /etc/nixos")
          machine.succeed("cp ${oldStateFile} /etc/nixos/vexos.json && chmod 644 /etc/nixos/vexos.json")
          machine.succeed(f"{candidate}/sw/bin/vexctl migrate")
          migrated = json.loads(machine.succeed("cat /etc/nixos/vexos.json"))
          expected = json.loads('${builtins.toJSON state}')
          for doc in (migrated, expected):
              doc.pop("$schema", None)
          assert migrated == expected, f"migration gave {migrated}"

      with subtest("the system switches to the candidate"):
          machine.succeed(f"{candidate}/bin/switch-to-configuration test")
          assert machine.succeed("readlink -f /run/current-system").strip() == candidate

      with subtest("the candidate's services answer"):
          machine.wait_for_unit("sshd.service")
          machine.wait_for_open_port(22)
          machine.succeed("id ${state.user.name}")
          root_hash = machine.succeed("getent shadow root | cut -d: -f2").strip()
          assert root_hash.startswith("!") or root_hash == "*", f"root is not locked: {root_hash!r}"
          machine.succeed("/run/current-system/sw/bin/vexctl status")
          machine.succeed("/run/current-system/sw/bin/vexctl validate")
    '';
  }
)
