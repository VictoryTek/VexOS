# Boot entries for operating systems on other disks (UEFI only): each is
# registered with the firmware boot menu and, under Limine, added to Limine's
# own menu. Runs once per boot; a no-op when no other EFI System Partition exists.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.vexos.boot;
  limine = cfg.loader == "limine" && !config.boot.loader.limine.enrollConfig;

  discovery = pkgs.writeShellScript "vexos-boot-discovery" ''
    set -euo pipefail

    ESP_PARTTYPE="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
    USE_LIMINE=${if limine then "1" else "0"}
    LIMINE_CONF="${config.boot.loader.efi.efiSysMountPoint}/limine/limine.conf"
    BEGIN="#-- BEGIN vexos-boot-discovery (generated) --"
    END="#-- END vexos-boot-discovery --"
    entries="$(mktemp)"
    log() { echo "[boot-discovery] $*"; }

    primary_esp="$(findmnt -n -o SOURCE ${config.boot.loader.efi.efiSysMountPoint} 2>/dev/null || true)"
    nvram="$(efibootmgr 2>/dev/null || true)"

    register() {
      local disk="$1" part="$2" loader="$3" label="$4"
      if grep -qF -- "$label" <<<"$nvram"; then
        log "already registered: $label"
      elif out="$(efibootmgr --create --disk "$disk" --part "$part" --loader "$loader" --label "$label" 2>&1)"; then
        log "registered: $label"
      else
        log "could not register $label: $out"
      fi
    }

    limine_entry() {
      local partuuid="$1" path="$2" title="$3"
      [ "$USE_LIMINE" = "1" ] && [ -n "$partuuid" ] || return 0
      printf '/%s\n    protocol: efi\n    path: guid(%s):/%s\n' "$title" "$partuuid" "$path" >> "$entries"
    }

    while read -r disk type; do
      [ "$type" = "disk" ] || continue
      while IFS= read -r line; do
        ptype="$(sed -n 's/.*type=\([^,]*\).*/\1/p' <<<"''${line,,}")"
        [ "$ptype" = "$ESP_PARTTYPE" ] || [ "$ptype" = "ef" ] || continue
        dev="''${line%% :*}"
        partuuid="$(sed -n 's/.*uuid=\([A-Fa-f0-9-]*\).*/\1/p' <<<"$line" | tr '[:upper:]' '[:lower:]')"
        [ -b "$dev" ] || continue
        [ "$dev" = "$primary_esp" ] && continue
        part="$(lsblk -no PARTN "$dev" 2>/dev/null || true)"
        [ -n "$part" ] || continue
        tag="''${partuuid:0:8}"
        [ -n "$tag" ] || tag="''${dev##*/}"

        mnt="$(mktemp -d)"
        if ! mount -r -t vfat "$dev" "$mnt" 2>/dev/null; then
          log "cannot mount $dev: skipped"
          rmdir "$mnt"
          continue
        fi

        if [ -f "$mnt/EFI/Microsoft/Boot/bootmgfw.efi" ]; then
          register "/dev/$disk" "$part" '\EFI\Microsoft\Boot\bootmgfw.efi' "Windows Boot Manager [$tag]"
          limine_entry "$partuuid" "EFI/Microsoft/Boot/bootmgfw.efi" "Windows Boot Manager [$tag]"
        fi

        for entry in \
          "EFI/ubuntu/shimx64.efi:Ubuntu" \
          "EFI/fedora/shimx64.efi:Fedora" \
          "EFI/arch/grubx64.efi:Arch Linux" \
          "EFI/debian/shimx64.efi:Debian" \
          "EFI/pop/shimx64.efi:Pop!_OS" \
          "EFI/manjaro/grubx64.efi:Manjaro" \
          "EFI/limine/BOOTX64.EFI:Limine" \
          "EFI/systemd/systemd-bootx64.efi:systemd-boot"; do
          path="''${entry%%:*}"
          name="''${entry##*:}"
          if [ -f "$mnt/$path" ]; then
            register "/dev/$disk" "$part" "\\''${path//\//\\}" "$name [$tag]"
            limine_entry "$partuuid" "$path" "$name [$tag]"
            break
          fi
        done

        umount "$mnt"
        rmdir "$mnt"
      done < <(sfdisk --dump "/dev/$disk" 2>/dev/null)
    done < <(lsblk -rno NAME,TYPE)

    # Replace only the generated block of Limine's config, and only when it
    # changes, so the path unit below does not retrigger itself.
    if [ "$USE_LIMINE" = "1" ] && [ -f "$LIMINE_CONF" ] &&
      { [ -s "$entries" ] || grep -qxF -- "$BEGIN" "$LIMINE_CONF"; }; then
      awk -v b="$BEGIN" -v e="$END" '
        $0 == b { skip = 1 }
        !skip { print }
        $0 == e { skip = 0 }
      ' "$LIMINE_CONF" > "$LIMINE_CONF.new"
      if [ -s "$entries" ]; then
        { echo "$BEGIN"; cat "$entries"; echo "$END"; } >> "$LIMINE_CONF.new"
      fi
      if cmp -s "$LIMINE_CONF.new" "$LIMINE_CONF"; then
        rm -f "$LIMINE_CONF.new"
      else
        mv "$LIMINE_CONF.new" "$LIMINE_CONF"
        sync -f "$LIMINE_CONF"
      fi
    fi
    rm -f "$entries"
    log "done"
  '';
in
{
  config = lib.mkIf (cfg.firmware == "uefi") {
    assertions = [
      {
        assertion = !config.boot.loader.systemd-boot.enable;
        message = "systemd-boot is not offered; VexOS boots with Limine, or GRUB on BIOS.";
      }
    ];

    # A rebuild rewrites Limine's config; the path unit restores the block.
    systemd.paths.vexos-boot-discovery = lib.mkIf limine {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "${config.boot.loader.efi.efiSysMountPoint}/limine/limine.conf";
    };

    systemd.services.vexos-boot-discovery = {
      description = "Boot entries for operating systems on other disks";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" ];
      path = [
        pkgs.efibootmgr
        pkgs.util-linux
        pkgs.gawk
        pkgs.gnused
        pkgs.coreutils
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = discovery;
      };
    };
  };
}
