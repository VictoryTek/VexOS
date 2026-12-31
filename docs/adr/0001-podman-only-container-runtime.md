# 0001. Podman is the only container runtime

Status: proposed

## Context

vexos-nix shipped both Docker and Podman server modules. 26 container modules set `virtualisation.oci-containers.backend` to Docker by default, and the desktop development module enabled Docker 29. Two runtimes meant two code paths per module, and only one of them was ever exercised.

## Decision

VexOS runs every container on Podman, on every role. Podman's Docker-compatible socket and `docker` command alias are on, so Dockhand (the one container UI kept) and existing `docker` habits keep working. No module offers Docker.

`core/containers.nix` turns Podman on for every role, so no setting or service has to. Containers root runs on the default network reach each other by name. Rootless containers have no name resolution by default; they need a shared named network (`docker network create`). The primary user is not in the `podman` group: a member of it can gain root through the socket without a password. The user's own `docker` commands run rootless, and the root socket needs `sudo`. The user also has a rootless API socket at `$XDG_RUNTIME_DIR/podman/podman.sock`; a tool that speaks the Docker API reaches it only with `DOCKER_HOST` pointing there, which nothing sets. No scheduled prune runs, because `podman system prune` deletes stopped containers, on desktops as much as servers.

## Consequences

- One runtime path to test per container module.
- The primary user can run rootless containers. Images and stopped containers stay until someone removes them.
- Every running container on the current servers moves at cutover. Docker named volumes (under `/var/lib/docker/volumes`) do not carry over by themselves: each one must be copied to Podman's storage, or the module switched to a bind mount, per machine. [Moving Docker data](../docker-migration.md) records how to copy and recover them. The cutover plan is not settled yet; it needs its own discussion before the first server moves.
- Images or compose files that assume Docker-only features (for example Docker's own networking) may need changes.

## Enforced by

`core/containers.nix` asserts that `virtualisation.docker.enable` and `virtualisation.docker.rootless.enable` are off and `virtualisation.oci-containers.backend` is `podman`, so evaluation fails otherwise. `scripts/ci/test-lints.sh` checks both failures. The `vm-desktop` and `vm-server` tests run containers as root and as the primary user, resolve one by name, reach the socket, and check that the user is not in the `podman` group and no prune timer runs.
