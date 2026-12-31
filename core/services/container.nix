# What every catalog service that runs as a container shares
# (docs/adr/0017-service-catalog.md). Merge the result into the service's
# `virtualisation.oci-containers.containers.<name>`.
{ pkgs }:
{
  name,
  tag,
  digest,
  hash,
}:
{
  image = "${name}:${tag}";
  # Fetched when the system is built, pinned by digest: the service starts
  # without a registry, and a rollback starts the version it had.
  imageFile = pkgs.dockerTools.pullImage {
    imageName = name;
    imageDigest = digest;
    inherit hash;
    finalImageTag = tag;
  };
  # The host's network, so that the firewall decides who reaches a port. A
  # published container port passes it by.
  networks = [ "host" ];
}
