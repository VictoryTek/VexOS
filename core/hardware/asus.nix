# ASUS ROG/TUF laptops, opt-in with vexos.hardware.asus.enable: asusd (fan
# curves, power profiles, keyboard lighting), supergfxd (GPU switching), the
# asusctl tools, an optional battery charge limit and a keyboard light for
# HID LampArray controllers. These need ASUS WMI/ACPI interfaces that only
# ROG/TUF laptops have; leave it off on ASUS desktop boards and in VMs.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.hardware.asus;

  # ITE controller 0B05:19B6 on I2C-HID (for example TUF A16 FA608UP) exposes
  # only the standard HID LampArray reports, which neither hid-asus nor asusd
  # drives. The service takes the controller out of autonomous mode and sets
  # white; the ASUS copy of the collection (0x31-0x36) is driven too. Applied
  # twice, a few seconds apart, so a late hid-generic to hid_asus rebind
  # cannot undo it. It exits 0 on models without the device.
  lampArrayOn =
    pkgs.writers.writePython3 "asus-lamparray-on"
      {
        flakeIgnore = [
          "E501"
          "E741"
        ];
      }
      ''
        import fcntl
        import glob
        import os
        import struct
        import sys
        import time


        def find_node():
            # No such HID device at all (other ASUS models): do not wait.
            if not glob.glob("/sys/bus/hid/devices/0018:0B05:19B6.*"):
                return None
            for _ in range(20):
                hits = glob.glob("/sys/bus/hid/devices/0018:0B05:19B6.*/hidraw/hidraw*")
                if hits:
                    return "/dev/" + os.path.basename(sorted(hits)[-1])
                time.sleep(0.5)
            return None


        def apply(node):
            try:
                fd = os.open(node, os.O_RDWR)
            except OSError as err:
                # Node vanished (driver rebind); the caller looks it up again.
                print("cannot open %s: %s" % (node, err), file=sys.stderr)
                return False
            try:
                def ioc(nr, buf):
                    fcntl.ioctl(fd, 0xC0004800 | (len(buf) << 16) | nr, buf, True)
                    return buf

                ok = False
                # (attributes, range update, control) report IDs: standard, then ASUS copy.
                for base in (0x40, 0x30):
                    try:
                        attrs = bytearray(23)
                        attrs[0] = base + 1
                        count = struct.unpack_from("<H", ioc(7, attrs), 1)[0]
                        ioc(6, bytearray([base + 6, 0]))  # autonomous mode off
                        ioc(6, bytearray(struct.pack("<BBHH4B", base + 5, 1, 0, max(count, 1) - 1, 255, 255, 255, 255)))
                        ok = True
                    except OSError as err:
                        print("report base 0x%02x failed: %s" % (base, err), file=sys.stderr)
                return ok
            finally:
                os.close(fd)


        node = find_node()
        if node is None:
            print("no 0B05:19B6 hidraw device found; nothing to do")
            sys.exit(0)

        ok = apply(node)
        time.sleep(4)
        node = find_node()
        ok = (node is not None and apply(node)) or ok
        sys.exit(0 if ok else 1)
      '';
in
{
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.vexos.platform != "qemu";
        message = "vexos.hardware.asus.enable needs an ASUS laptop; asusd and supergfxd fail in a QEMU guest.";
      }
    ];

    # asusd also turns supergfxd on; it is explicit so it stays on.
    services.asusd.enable = true;
    services.supergfxd.enable = true;

    # `asusctl profile` switches Quiet, Balanced and Performance through it.
    services.power-profiles-daemon.enable = true;

    # asusctl and rog-control-center; the supergfxd module adds supergfxctl.
    environment.systemPackages = [ pkgs.asusctl ];

    # asusd 6.x has no per-user service; the CLI sets the mode at boot and
    # asusd persists it. asusd registers its D-Bus name before the Aura
    # subsystem finishes the USB handshake, so wait, then retry.
    systemd.services.asus-aura-init = {
      description = "Set ASUS keyboard Aura to static white";
      requires = [ "asusd.service" ];
      after = [ "asusd.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "asus-aura-init" ''
          ${pkgs.systemd}/bin/busctl wait --system --timeout=30 org.asuslinux.Daemon 2>/dev/null || true
          for i in 1 2 3 4 5; do
            ${pkgs.asusctl}/bin/asusctl aura effect static -c ffffff && exit 0
            sleep 2
          done
          exit 1
        '';
      };
    };

    # Boot is covered by the udev rule; only resume needs the sleep targets.
    services.udev.extraRules = ''
      SUBSYSTEM=="hidraw", ACTION=="add", KERNELS=="0018:0B05:19B6.*", TAG+="systemd", ENV{SYSTEMD_WANTS}+="asus-lamparray.service"
    '';

    systemd.services.asus-lamparray = {
      description = "Light the ASUS keyboard via HID LampArray";
      wantedBy = [
        "suspend.target"
        "hibernate.target"
        "hybrid-sleep.target"
        "suspend-then-hibernate.target"
      ];
      after = [
        "suspend.target"
        "hibernate.target"
        "hybrid-sleep.target"
        "suspend-then-hibernate.target"
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lampArrayOn;
      };
    };

    # Ordered after asusd, which restores its own saved threshold when it starts.
    # The kernel's power_supply threshold, written at every boot: the path
    # asusd uses itself. A machine without BAT0 skips with a message.
    systemd.services.asus-battery-charge-limit = lib.mkIf (cfg.batteryChargeLimit < 100) {
      description = "Set ASUS battery charge limit to ${toString cfg.batteryChargeLimit}%";
      after = [ "asusd.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "asus-battery-charge-limit" ''
          f=/sys/class/power_supply/BAT0/charge_control_end_threshold
          if [ -e "$f" ]; then
            echo ${toString cfg.batteryChargeLimit} > "$f"
          else
            echo "asus-battery-charge-limit: $f not found, skipping"
          fi
        '';
      };
    };
  };
}
