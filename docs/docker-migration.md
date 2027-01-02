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

Stop the dump timers first, so that no dump runs behind your back and no timer starts a database again. Then dump the databases, while they run. vexos-nix has a dump service for each of these that you have enabled: `grimmory-mariadb-dump`, `home-registry-dump`, `humidor-dump`, `joplin-postgres-dump` and `mediamanager-dump`.

```bash
systemctl stop '*-dump.timer'
```

```bash
systemctl start joplin-postgres-dump     # writes /var/lib/joplin-server/dump/joplin.sql
```

For a database you run yourself, use its own dump tool. Each dump must finish without an error. Then stop every container, and check that none is left:

```bash
systemctl stop 'docker-*.service'
docker ps -q | xargs -r docker stop
docker ps -q                    # prints nothing
```

Define this command, which archives a directory, or one file in it, with owners and attributes. The archive gets its `.tar` name only once it matches the source:

```bash
archive() {   # archive NAME DIRECTORY [FILE]
  tar --numeric-owner --acls --xattrs -C "$2" -cpf "$1.partial" "${3:-.}" &&
    tar --numeric-owner --acls --xattrs -C "$2" -df "$1.partial" &&
    mv "$1.partial" "$1.tar" ||
    echo "FAILED: $1"
}
```

Archive every volume. One with another driver or with options is skipped: its directory here may be empty while nothing uses it.

```bash
while read -r v; do
  if ! kind="$(docker volume inspect --format '{{.Driver}} {{len .Options}}' "$v")"; then
    echo "FAILED: $v"
  elif [ "$kind" != "local 0" ]; then
    echo "SKIPPED: $v"
  else
    archive "$v" "$(docker volume inspect --format '{{.Mountpoint}}' "$v")"
  fi
done < volumes
```

Then archive, one each: every application's whole data directory, such as `/var/lib/joplin-server`, which also holds its database dumps and generated passwords; every other directory or single file in `mounts` that holds data or secrets; and `/etc/nixos`.

A service vexos-nix ran without a container, such as Jellyfin, keeps its directory through the move, and a newer version may upgrade it so that the old system cannot read it. If you have Jellyfin, ntfy or Scrutiny, stop them and archive their directories:

```bash
systemctl stop jellyfin
archive jellyfin /var/lib/jellyfin
systemctl stop ntfy-sh
archive ntfy /var/lib/private/ntfy-sh
# The collector's timer would start Scrutiny again.
systemctl stop scrutiny-collector.timer scrutiny-collector scrutiny influxdb2
archive scrutiny /var/lib/private/scrutiny
archive influxdb2 /var/lib/influxdb2
```

```bash
archive authelia /var/lib/authelia
archive jwt-secret /root/secrets jwt_secret     # a single file
```

Go on only when nothing says `FAILED`.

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
| Volume `uptime-kuma-data` | `/var/lib/uptime-kuma`, [below](#uptime-kuma) |
| `/var/lib/private/ntfy-sh` | The same path, nothing to copy: users and messages are taken over. |
| `/var/lib/private/scrutiny` and `/var/lib/influxdb2` | The same paths, nothing to copy: disks and results are taken over. |
| Volume `mealie-data` | No service yet ([#38](https://github.com/VictoryTek/VexOS/issues/38)). Keep the volume and its archive until the service arrives. |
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
  [ ! -e "$d" ] || { aside="$(mktemp -d "$d.aside.XXXXXX")" && mv "$d" "$aside/"; }
done
[ ! -e data ] && [ ! -e letsencrypt ] &&
  cp -a /var/lib/docker/volumes/npm-data/_data data &&
  cp -a /var/lib/docker/volumes/npm-letsencrypt/_data letsencrypt &&
  chmod 0700 data letsencrypt
diff -r --no-dereference /var/lib/docker/volumes/npm-data/_data data
diff -r --no-dereference /var/lib/docker/volumes/npm-letsencrypt/_data letsencrypt
exit
```

Both `diff` commands print nothing. Then run `vex service-enable nginx-proxy-manager`, or `sudo systemctl start podman-nginx-proxy-manager` if it was already on. Your login and proxy hosts come with the data. Two things change:

- It listens on ports 80 and 443, where vexos-nix used 8881 and 8444. Change the port forwards on your router.
- It uses the host's network. A proxy host that forwards to `172.17.0.1` or to a container's name must point to `127.0.0.1` and the port the target listens on.

### Uptime Kuma

First see which database it used:

```bash
sudo cat /var/lib/docker/volumes/uptime-kuma-data/_data/db-config.json
```

`sqlite`, or no such file, moves as below. VexOS runs SQLite only: with `embedded-mariadb` or `mariadb` it would start empty, so keep the volume and set up monitoring again.

```bash
sudo -i
systemctl stop uptime-kuma 2>/dev/null   # in case it is already on
cd /var/lib
[ ! -L uptime-kuma ] || rm uptime-kuma   # only the link to private/uptime-kuma
for d in uptime-kuma private/uptime-kuma; do
  [ ! -e "$d" ] || { aside="$(mktemp -d "$d.aside.XXXXXX")" && mv "$d" "$aside/"; }
done
[ ! -e uptime-kuma ] && [ ! -e private/uptime-kuma ] &&
  cp -a /var/lib/docker/volumes/uptime-kuma-data/_data uptime-kuma
diff -r --no-dereference /var/lib/docker/volumes/uptime-kuma-data/_data uptime-kuma
exit
```

`diff` prints nothing. Then run `vex service-enable uptime-kuma`, or `sudo systemctl start uptime-kuma` if it was already on. The service moves the directory to `/var/lib/private/uptime-kuma`, leaves a link at `/var/lib/uptime-kuma` and takes over the files. It uses the host's network, so a monitor of `172.17.0.1` or of a container's name must point to `127.0.0.1` and the port.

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

**A service starts empty or broken.** Stop it and copy again from `/var/lib/docker`: the Nginx Proxy Manager and Uptime Kuma commands move the old attempt aside; for a volume, remove the container and then the Podman copy (`podman volume rm NAME`) first.

**Go back to vexos-nix.** The old containers start by themselves when the old system boots, so put the data right first, on VexOS. Docker's volumes are as you left them. Bind mounts are shared by both systems, and a database or an application that a newer version has upgraded may not start on the old one.

1. In a root shell, stop every container and service: `systemctl stop 'podman-*.service' uptime-kuma.service jellyfin.service ntfy-sh.service scrutiny-collector.timer scrutiny-collector.service scrutiny.service influxdb2.service`, then `podman stop --all`. `podman ps -q` must print nothing.
2. Keep what was made on VexOS, which the Docker volumes do not have. In a new directory, define `archive` as in [section 2](#2-stop-and-back-up) and use it on each `/var/lib/<service>`, on each bind-mounted directory or file that ran on VexOS, and on each Podman volume (`podman volume inspect --format '{{.Mountpoint}} {{.Options}}' NAME`). Where the options name a share or another disk, archive the data there instead: the mountpoint may be empty while nothing uses it. Go on only when nothing says `FAILED`.
3. Put the old data back into each of those bind mounts, and into `/var/lib/jellyfin`, `/var/lib/private/ntfy-sh`, `/var/lib/private/scrutiny` and `/var/lib/influxdb2` if you archived them, from the archives made on vexos-nix. Leave alone a library you did not archive. A directory is emptied but kept, because it may be a mount point:

   ```bash
   cd /root/docker-migration
   sha256sum -c SHA256SUMS &&
     find /var/lib/authelia -xdev -mindepth 1 -delete &&
     tar --numeric-owner --acls --xattrs --xattrs-include='*' -C /var/lib/authelia -xpf authelia.tar
   ```

   A single file is only unpacked over, after the same checksum check: `tar --numeric-owner --acls --xattrs --xattrs-include='*' -C /root/secrets -xpf jwt-secret.tar`.
4. Reboot, pick the old generation in the boot menu, and restore `/etc/nixos` as [ADR 0020](adr/0020-migration-from-vexos-nix.md) describes.

**Restore from an archive**, when `/var/lib/docker` or the disk is gone. Check it with `sha256sum -c SHA256SUMS`, then unpack into an empty directory:

```bash
tar --numeric-owner --acls --xattrs --xattrs-include='*' -C /var/lib/authelia -xpf authelia.tar
```

A volume goes back into Podman:

```bash
podman volume create NAME
podman volume import NAME NAME.tar
```

For Nginx Proxy Manager, unpack `npm-data.tar` and `npm-letsencrypt.tar` into its two directories, and `uptime-kuma-data.tar` into `/var/lib/uptime-kuma`. If a database does not start from its files, load the dump from step 2 into an empty database with the database's own tool.

## 6. Clean up

Only when every service has been checked and you no longer want to boot vexos-nix. This cannot be undone:

```bash
sudo rm -rf /var/lib/docker
```

Delete `/root/docker-migration` too, or keep it somewhere safe: it holds secrets.
