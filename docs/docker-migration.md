# Moving Docker data from vexos-nix to VexOS

VexOS runs Podman only ([ADR 0001](adr/0001-podman-only-container-runtime.md)). Moving a machine in place leaves Docker's data on disk under `/var/lib/docker`, but nothing reads it. This page copies it to where VexOS looks, and gets it back when that goes wrong. It covers container data; the move itself is [ADR 0020](adr/0020-migration-from-vexos-nix.md). No real machine has been through it yet ([#42](https://github.com/VictoryTek/VexOS/issues/42)).

Three rules:

- **Copy, never move.** `/var/lib/docker` stays as it is until the last step.
- **Run everything in a root shell** (`sudo -i`). On VexOS, `docker` without `sudo` is a rootless Podman with its own, empty storage.
- **The old system can be booted for a limited time.** The weekly clean-up deletes generations older than 14 days, and the boot menu lists the last 10. Check everything within two weeks and before ten rebuilds.

## 1. Take stock, on vexos-nix

Do this while the containers run. NixOS removes a container when its service stops, and its list of mounts goes with it.

```bash
sudo -i
mkdir -m 0700 /root/docker-migration && cd /root/docker-migration

docker info --format '{{.DockerRootDir}}' > docker-root
docker ps -a --format '{{.Names}} {{.Image}} {{.Status}}' > containers
docker ps -aq | xargs -r docker inspect > inspect.json
docker ps -aq | xargs -r docker inspect --format \
  '{{$n := .Name}}{{range .Mounts}}{{$n}} {{.Type}} {{.Source}} -> {{.Destination}}{{println}}{{end}}' > mounts
docker volume ls -q > volumes
xargs -r docker volume inspect --format '{{.Name}} {{.Driver}} {{.Options}} {{.Mountpoint}}' < volumes > volume-details
```

`inspect.json` holds the passwords the containers got through their environment. Keep the directory private.

Read the results:

- `mounts` lists what every container uses, as `volume` or `bind`. A volume with a long hex name is one the image asked for; it holds data all the same.
- `volumes` also lists volumes no container uses now. Decide which of those still matter.
- A volume with another driver than `local`, or with options (an NFS or SMB share), keeps its data elsewhere. Note its options and create it again on Podman; there is nothing to copy here. Back it up where it lives.
- For each bind mount, note which disk or share it is on: `findmnt -T <path> -o TARGET,SOURCE,UUID,FSTYPE`. After the move the same command must show the same disk, or the service starts on an empty directory.
- Files a container wrote outside its mounts are lost with it. `docker diff <name>` shows them; `docker cp` saves them.

## 2. Stop and back up

Dump the databases first, while they run. vexos-nix has a dump service for each of these that you have enabled: `grimmory-mariadb-dump`, `home-registry-dump`, `humidor-dump`, `joplin-postgres-dump` and `mediamanager-dump`.

```bash
systemctl start joplin-postgres-dump     # writes /var/lib/joplin-server/dump/joplin.sql
```

For a database you run yourself, use its own dump tool. Each must finish without an error. Then stop the dump timers, which would start a database again, stop every container, and check that none is left:

```bash
systemctl stop '*-dump.timer'
systemctl stop 'docker-*.service'
docker ps -q | xargs -r docker stop
docker ps -q                    # prints nothing
```

Archive every volume with its owners and attributes, and compare each archive with its source. A volume with another driver or with options is skipped: its directory here may be empty while nothing uses it.

```bash
while read -r v; do
  if [ "$(docker volume inspect --format '{{.Driver}} {{len .Options}}' "$v")" != "local 0" ]; then
    echo "SKIPPED: $v"
    continue
  fi
  dir="$(docker volume inspect --format '{{.Mountpoint}}' "$v")"
  tar --numeric-owner --acls --xattrs -C "$dir" -cpf "$v.partial" . &&
    tar --numeric-owner --acls --xattrs -C "$dir" -df "$v.partial" &&
    mv "$v.partial" "$v.tar" ||
    echo "FAILED: $v"
done < volumes
```

Go on only when nothing says `FAILED`.

Then archive, one each: every application's whole data directory, such as `/var/lib/joplin-server`, which also holds its database dumps and generated passwords; every other directory or single file in `mounts` that holds data or secrets; and `/etc/nixos`.

```bash
tar --numeric-owner --acls --xattrs -C /var/lib/authelia -cpf authelia.tar .
```

Large libraries (media, photos, books) stay where they are; your normal backups cover them. Then:

```bash
sha256sum ./*.tar > SHA256SUMS
```

Copy `/root/docker-migration` to another disk or machine, and run `sha256sum -c SHA256SUMS` on the copy. The archives hold private keys and passwords.

## 3. Copy the data, on VexOS

Move the machine to VexOS. Before you enable a service or start a container, run `findmnt -T` on each of its bind mounts: it must show the same disk or share as in step 1. Copy a service's data before you enable it: a service started on an empty directory creates fresh data, and Nginx Proxy Manager then lets the first visitor claim its administrator account.

### Where vexos-nix data goes

| vexos-nix data | On VexOS |
|---|---|
| Volumes `npm-data` and `npm-letsencrypt` | `/var/lib/nginx-proxy-manager/data` and `letsencrypt`, below |
| `/var/lib/dockhand` | The same path, nothing to copy. If you had set another directory, copy it there. |
| Volumes `uptime-kuma-data` and `mealie-data` | No service yet ([#99](https://github.com/VictoryTek/VexOS/issues/99), [#38](https://github.com/VictoryTek/VexOS/issues/38)). Keep the volume and its archive until the service arrives. |
| Volume `maintainerr-data` | Undecided ([#8](https://github.com/VictoryTek/VexOS/issues/8)). Keep the volume and its archive. |
| Volumes `portainer-data`, `arcane-data` and `homepage-config` | Services VexOS drops. Keep the archive if you want the settings. |
| Bind-mounted directories of other services | They stay in place, untouched, until VexOS has the service ([parity list](parity.md#8-server-services)). |

### Nginx Proxy Manager

```bash
sudo -i
systemctl stop podman-nginx-proxy-manager 2>/dev/null   # in case it is already on
install -d -m 0700 /var/lib/nginx-proxy-manager
cd /var/lib/nginx-proxy-manager
for d in data letsencrypt; do
  if [ -e "$d" ]; then mv "$d" "$d.aside-$(date +%s)"; fi
done
cp -a /var/lib/docker/volumes/npm-data/_data data
cp -a /var/lib/docker/volumes/npm-letsencrypt/_data letsencrypt
chmod 0700 data letsencrypt
diff -r --no-dereference /var/lib/docker/volumes/npm-data/_data data
diff -r --no-dereference /var/lib/docker/volumes/npm-letsencrypt/_data letsencrypt
exit
```

Both `diff` commands print nothing. Then run `vex service-enable nginx-proxy-manager`, or `sudo systemctl start podman-nginx-proxy-manager` if it was already on. Your login and proxy hosts come with the data. Two things change:

- It listens on ports 80 and 443, where vexos-nix used 8881 and 8444. Change the port forwards on your router.
- It uses the host's network. A proxy host that forwards to `172.17.0.1` or to a container's name must point to `127.0.0.1` and the port the target listens on.

### Containers you run yourself

A bind mount needs nothing: keep the same path. A named volume goes into a Podman volume of the same name:

```bash
sudo -i
podman volume create NAME
tar --numeric-owner --acls --xattrs -C /var/lib/docker/volumes/NAME/_data -cf - . |
  podman volume import NAME -
```

Then create the container again, with `sudo` and the image tag from `containers`, and upgrade it only once it works. For a Compose stack, keep the project name, which starts the name of each volume. Compose warns that it did not create the volume; to say so, give the volume `external: true` and `name:` with its full name in the file.

## 4. Check

For each service: log in, open something you know is there, write something, reboot and look again.

## 5. Recover

**A service starts empty or broken.** Stop it and copy again from `/var/lib/docker`: the Nginx Proxy Manager commands move the old attempt aside; for a volume, remove the container and then the Podman copy (`podman volume rm NAME`) first.

**Go back to vexos-nix.** The old containers start by themselves when the old system boots, so put the data right first, on VexOS:

1. Stop every container: `sudo systemctl stop 'podman-*.service'`, then `sudo podman stop --all`.
2. Changes made on VexOS are not in the Docker volumes. Copy `/var/lib/<service>` elsewhere if you want them.
3. Bind mounts are shared by both systems, and a database or an application that a newer version has upgraded may not start on the old one. For each one that ran on VexOS, move the directory aside and restore it from its archive, as below.
4. Reboot, pick the old generation in the boot menu, and restore `/etc/nixos` as [ADR 0020](adr/0020-migration-from-vexos-nix.md) describes. Docker finds its volumes as you left them.

**Restore from an archive**, when `/var/lib/docker` or the disk is gone. Check it with `sha256sum -c SHA256SUMS`, then unpack into an empty directory:

```bash
tar --numeric-owner --acls --xattrs --xattrs-include='*' -C /var/lib/authelia -xpf authelia.tar
```

A volume goes back into Podman:

```bash
podman volume create NAME
podman volume import NAME NAME.tar
```

For Nginx Proxy Manager, unpack `npm-data.tar` and `npm-letsencrypt.tar` into its two directories. If a database does not start from its files, load the dump from step 2 into an empty database with the database's own tool.

## 6. Clean up

Only when every service has been checked and you no longer want to boot vexos-nix. This cannot be undone:

```bash
sudo rm -rf /var/lib/docker
```

Delete `/root/docker-migration` too, or keep it somewhere safe: it holds secrets.
