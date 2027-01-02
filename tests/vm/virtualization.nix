# The virtualization feature on a headless server: the primary user starts a
# UEFI guest with a virtual TPM on the system and the session daemon, and
# turning the setting off removes the daemons (docs/adr/0035-virtualization.md).
# The guest has no disk and is emulated, so the test needs no nested KVM.
{ pkgs, vexos }:
let
  state = (builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json)) // {
    virtualization.enable = true;
  };
  guest = pkgs.writeText "guest.xml" ''
    <domain type="qemu">
      <name>probe</name>
      <memory unit="MiB">256</memory>
      <vcpu>1</vcpu>
      <os firmware="efi">
        <type arch="x86_64" machine="q35">hvm</type>
      </os>
      <features><acpi/></features>
      <devices>
        <tpm model="tpm-crb">
          <backend type="emulator" version="2.0"/>
        </tpm>
      </devices>
    </domain>
  '';
in
pkgs.testers.runNixOSTest {
  name = "vexos-virtualization";

  nodeDefaults = ./role-defaults.nix;
  nodes.machine = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      inherit state;
    };
    specialisation.off.configuration.vexos.virtualization.enable = pkgs.lib.mkOverride 40 false;
    virtualisation = {
      memorySize = 4096;
      cores = 2;
    };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    def user(command):
        return machine.succeed(f"su - vex -c '{command}'")

    system = "virsh -c qemu:///system"

    with subtest("the primary user manages the system daemon without sudo"):
        user(f"{system} list --all")
        user(f"{system} create ${guest}")
        assert "running" in user(f"{system} domstate probe")

    with subtest("the guest runs unprivileged, with a TPM and UEFI firmware"):
        # QEMU renames its threads, so match its command line.
        processes = machine.succeed("ps -ww -eo user:32=,args=")
        owners = [l.split()[0] for l in processes.splitlines() if "guest=probe" in l]
        assert owners == ["qemu-libvirtd"], owners
        machine.succeed("pgrep -x swtpm")
        xml = user(f"{system} dumpxml probe")
        assert "<loader" in xml and "nix-ovmf" in xml, xml
        user(f"{system} destroy probe")

    with subtest("the NAT network starts when asked"):
        info = user(f"{system} net-info default")
        assert "Active:         no" in info, info
        user(f"{system} net-start default")
        machine.succeed("ip link show virbr0")
        user(f"{system} net-destroy default")

    with subtest("the primary user runs a guest on their own session daemon"):
        # Lingering gives the user the runtime directory a login session has.
        machine.succeed("loginctl enable-linger vex")
        uid = machine.succeed("id -u vex").strip()
        machine.wait_for_unit(f"user@{uid}.service")
        session = f"XDG_RUNTIME_DIR=/run/user/{uid} virsh -c qemu:///session"
        user(f"{session} create ${guest}")
        user(f"{session} destroy probe")

    with subtest("no other hypervisor daemon"):
        machine.fail("command -v cloud-hypervisor")
        machine.succeed("test $(readlink -f /etc/systemd/system/virtchd.service) = /dev/null")

    with subtest("vex lists the virtualization recipes"):
        recipes = machine.succeed("vex --list")
        assert "virtualization-enable" in recipes and "virtualization-disable" in recipes, recipes

    with subtest("turning it off stops the daemons and keeps their data"):
        switch = "/run/booted-system/specialisation/off/bin/switch-to-configuration test"
        machine.succeed(switch)
        machine.fail("systemctl is-active libvirtd.service")
        machine.fail("systemctl is-active libvirtd.socket")
        machine.fail("command -v virsh")
        machine.fail("id -nG vex | grep -qw libvirtd")
        machine.succeed("test -d /var/lib/libvirt")

    with subtest("turning it on again leaves no failed unit"):
        machine.succeed("/run/booted-system/bin/switch-to-configuration test")
        user(f"{system} list --all")
        machine.succeed("/run/booted-system/bin/switch-to-configuration test")
        user(f"{system} list --all")
        failed = machine.succeed("systemctl --failed --no-legend")
        assert failed.strip() == "", failed
  '';
}
