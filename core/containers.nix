# Podman is the only container runtime on every role
# (docs/adr/0001-podman-only-container-runtime.md).
# scripts/ci/test-lints.sh checks that Docker and other backends fail evaluation.
{ config, ... }:
{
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
