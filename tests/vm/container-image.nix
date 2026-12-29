# A small container image built here, so the VM tests run containers offline.
{ pkgs }:
pkgs.dockerTools.buildImage {
  name = "vexos-test";
  tag = "latest";
  copyToRoot = pkgs.buildEnv {
    name = "vexos-test-root";
    paths = [
      pkgs.busybox
      (pkgs.writeTextDir "www/index.html" "vexos-container\n")
    ];
  };
}
