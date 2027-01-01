# 0017. Service catalog in the state file, read by vexctl

Status: accepted

## Context

vexos-nix kept enabled services in `server-services.nix`, with their names in `lib/server-service-names.nix`; `just service` edited it with regular expressions and `vexos-prune-services` removed dropped services from host files. [ADR 0003](0003-host-state-in-one-json-file.md) replaced the side-files with one typed state file, and [ADR 0016](0016-vex-recipes.md) says enabling a service is a `vexctl` call, not a recipe per service.

## Decision

A service is `vexos.services.<name>.enable`, a bool declared in `core/options.nix` by the issue that adds the service. The state file's schema, generated from those declarations, is the catalog: `vexctl service list`, `enable` and `disable` read the names from the schema embedded in `vexctl`, so no second name list exists. A name outside the catalog is refused before anything is written.

`vex services`, `vex service-enable <name>` and `vex service-disable <name>` call those commands (the last two with `--rebuild`). This adds a service category: server services are opt-in, one per declaration, grouped by purpose as in `docs/parity.md` §8.

`vexctl secrets-init` creates the host's ed25519 SSH key when it has none and prints the age recipient sops-nix derives from it ([ADR 0007](0007-no-personal-data-and-sops-secrets.md)). It writes nothing but the key.

Schema version 2 introduces `services`. Its migration removes the services `docs/parity.md` §8 drops (Alertmanager, Arcane, Attic, Caddy, Docker, Fluent Bit, Netdata, nginx, Portainer, Prometheus, Traefik) from a file that names them, and the group when nothing is left. Names that are still not in the catalog fail validation with a path, so a carried-over file cannot silently enable nothing.

## Consequences

- Adding a service is one option declaration; the catalog, the schema and the CLI follow.
- The CLI tests use a schema with two test services, so they do not change as services are added.
- A service module lives in `core/services/`, inert until its setting is on, so the setting works on every role. The server role is what services are meant for, and no role turns one on.
- A service that runs as a container pins its image by digest and is fetched when the system is built. It uses the host's network, so the NixOS firewall covers its port, which a published container port passes by. An enabled service opens that port to the LAN.
- Nginx Proxy Manager is the catalog's reverse proxy and holds ports 80, 443 and 81, and 3000 for its backend, which the firewall keeps closed. A later service that uses one of them moves to another port. It gets no preset login: a password declared in Nix would be world-readable, so the first visitor to port 81 creates the administrator, and the option description says so.
- A service keeps its data in `/var/lib/<name>/`, and disabling it leaves the data.
- A service that NixOS has a module for runs through that module, not in a container. Cockpit is one: its single setting turns on Cockpit, the Navigator, File Sharing and Identities plugins, and the Samba and NFS servers File Sharing manages, with no settings of its own. Its data stays where those servers keep it: SMB shares in Samba's registry and NFS exports in `/etc/exports.d`, not in `/var/lib/cockpit`.
- A plugin nixpkgs does not package lives next to its service in `core/services/`, pinned by version and hash. The 45Drives plugins are File Sharing and Identities taken from upstream's Debian packages (building them needs the whole JavaScript workspace) and Navigator copied from its source tag.
- The NixOS module lets a Cockpit session start from `localhost` only. VexOS drops that list from `cockpit.conf` with a `mkForce`, so Cockpit accepts the address the browser used.
- Jellyfin is in the `render` and `video` groups on every machine, and in the group of a NAS share's gid when that is `media` or `users`. A share whose gid belongs to another system group stays closed to it. The acceleration method is chosen in its dashboard: the NixOS module's own setting allows one device, and NVIDIA needs several. Where the media lies is chosen in its dashboard. `vexos.services.jellyfin.mediaMounts` names mounts Jellyfin waits for; without it, a remote share mounts when first read and a NAS that is away never keeps Jellyfin from starting.
- A service's units require the mounts its registered data directories are on or hold, so a data disk that did not mount keeps the service from starting instead of having it begin again in an empty directory. A service that reads media from another mount gets a `mediaMounts` setting when it can lose something by scanning an empty directory.
- The removed-service list is fixed in the migration. A service dropped later needs its own migration step.

## Enforced by

`scripts/ci/check-schema.sh` keeps the schema, and so the catalog, equal to the declarations. The `vexctl` CLI tests cover list, enable, disable and refusing an unknown name, `secrets-init` with stand-ins for `ssh-keygen` and `ssh-to-age`, and the migration case `vexctl/tests/migrations/v1/`; its unit tests cover the prune step. The `vm-services` test turns each service on and off on a running server: default off, reachable from another machine, then no listener, a closed port and the data kept. For Cockpit it also logs in from the other machine and reads a share over SMB and NFS; the `services-display` check builds every service next to a desktop session. For Jellyfin it mounts a NAS share, adds it as a library and transcodes on the CPU, and the `jellyfin-gpu-*` checks evaluate it on every GPU with a display and without. No test transcodes on a GPU: VA-API and Quick Sync on AMD and Intel, NVENC on NVIDIA (both driver branches, also headless, where the driver has to create its devices) and HDR tone mapping still need a real machine.
