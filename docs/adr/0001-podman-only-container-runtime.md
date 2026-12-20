# 0001. Podman is the only container runtime

Status: proposed

## Context

vexos-nix shipped both Docker and Podman server modules. 26 container modules set `virtualisation.oci-containers.backend` to Docker by default, and the desktop development module enabled Docker 29. Two runtimes meant two code paths per module, and only one of them was ever exercised.

## Decision

VexOS runs every container on Podman, on every role. Podman's Docker-compatible socket and `docker` command alias are on, so Dockhand (the one container UI kept) and existing `docker` habits keep working. No module offers Docker.

## Consequences

- One runtime path to test per container module.
- Rootless containers become possible later without another runtime switch.
- Every running container on the current servers moves at cutover. Docker named volumes (under `/var/lib/docker/volumes`) do not carry over by themselves: each one must be copied to Podman's storage, or the module switched to a bind mount, per machine. The cutover plan for this is not settled yet; it needs its own discussion before the first server moves.
- Images or compose files that assume Docker-only features (for example Docker's own networking) may need changes.

## Enforced by

`core/containers.nix` asserts that `virtualisation.docker.enable` and `virtualisation.docker.rootless.enable` are off and `virtualisation.oci-containers.backend` is `podman`, so evaluation fails otherwise. `scripts/ci/test-lints.sh` checks both failures.
