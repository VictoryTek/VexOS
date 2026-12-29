# Podman is the only container runtime on every role, with a `docker` command
# and the Docker API socket (docs/adr/0001-podman-only-container-runtime.md).
# The primary user stays out of the `podman` group, whose members control the
# root socket. scripts/ci/test-lints.sh checks that Docker and other backends
# fail evaluation.
{ config, ... }:
{
  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
    dockerSocket.enable = true;
    # Root's containers on the default network reach each other by name.
    defaultNetwork.settings.dns_enabled = true;
  };

  assertions = [
    {
      assertion = !config.virtualisation.docker.enable;
      message = "virtualisation.docker.enable is set: Podman is the only container runtime (docs/adr/0001-podman-only-container-runtime.md).";
    }
    {
      assertion = !config.virtualisation.docker.rootless.enable;
      message = "virtualisation.docker.rootless.enable is set: Podman is the only container runtime (docs/adr/0001-podman-only-container-runtime.md).";
    }
    {
      assertion = config.virtualisation.oci-containers.backend == "podman";
      message = "virtualisation.oci-containers.backend is \"${config.virtualisation.oci-containers.backend}\": Podman is the only container runtime (docs/adr/0001-podman-only-container-runtime.md).";
    }
  ];
}
