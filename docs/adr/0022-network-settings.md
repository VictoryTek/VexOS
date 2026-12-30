# 0022. Network settings: static IP, Tailscale and remote storage in the state file

Status: accepted

## Context

vexos-nix set the static IP, the NAS mounts and Tailscale in Nix side-files that bash scripts (`configure-network.py`, `attach-remote-storage.sh`, `detach-remote-storage.sh`) rewrote with regular expressions. Tailscale was on everywhere with no switch, and SSH accepted passwords with your own key baked into every build. [ADR 0003](0003-host-state-in-one-json-file.md) moves per-machine state into one typed file, [ADR 0007](0007-no-personal-data-and-sops-secrets.md) keeps credentials and personal keys out of the repository, and [ADR 0016](0016-vex-recipes.md) puts logic in `vexctl`.

## Decision

This adds a setting category: network settings, declared in `core/options.nix` and acted on by modules in `core/` that every role imports.

- `vexos.network.staticWired` is null (DHCP, the default) or `{ address, gateway, dns }`. It adds one NetworkManager profile with no interface binding, so a kernel rename of the interface does not lose it. A DHCP fallback profile for wired interfaces always exists. A rebuild that changes the wired setting drops a stale static profile and brings the declared one up.
- `vexos.tailscale.enable` is on by default. Routes advertised by other nodes are never accepted (set on the daemon and in `vex setup-tailscale`), because an overlapping subnet would redirect LAN traffic into the tunnel. Joining the tailnet is an interactive login, so `vex setup-tailscale` runs `tailscale up` after the rebuild.
- `vexos.storage.remote` lists NFS and CIFS shares to mount. A CIFS entry names a credentials file that exists on the machine (`username=` and `password=` lines), under the secret file rules of [ADR 0007](0007-no-personal-data-and-sops-secrets.md). The file's contents never enter the state file. A share's `gid` that NixOS already uses, such as `users` (100), names that group; any other gets a `media` group. Mounts are automounted with `nofail` so an absent NAS never blocks boot.
- On a machine with `display` on, the file manager finds SMB and NFS servers: Samba client, WS-Discovery in client mode (nothing listens on TCP for it), Avahi publishing. The file manager browses NFS with a userspace client, so no kernel NFS support or `rpcbind` runs for discovery; configuring an NFS share starts `rpcbind`, which the firewall keeps closed.
- SSH stays key-only unless `vexos.ssh.passwordLogin` ([ADR 0007](0007-no-personal-data-and-sops-secrets.md)). No key is baked into a build.
- `vexctl static-ip set|remove` and `vexctl remote-storage attach|detach|list` edit the state file with validation, replacing the scripts. `vex` recipes for them ship as a justfile fragment beside the module ([ADR 0016](0016-vex-recipes.md)).

Not carried over: the CIFS `options` override and the old option rename shim; SMB1 (`client min protocol = NT1`) is not enabled.

## Consequences

- A static IP or a NAS mount is a validated state change, visible in `vexos.json`, and a typo fails before a rebuild.
- A machine on a tailnet other than yours, or one that wants no Tailscale, sets `tailscale.enable` false.
- NAS devices that speak only SMB1 are not browsable; they need a firmware update or `local.nix`.

## Enforced by

Fixtures `desktop-network` (static IP, NFS and CIFS mounts) and `desktop-no-tailscale`, built by `scripts/ci/eval-systems.sh`; `scripts/ci/check-schema.sh` rejects bad addresses and mounts (`tests/schema-invalid/`); `vexctl`'s tests cover the subcommands; the desktop VM test checks the services, the static profile and that only SSH listens beyond loopback and the LAN discovery ports. Not enforced: the credentials file's content, which exists only on the machine.
