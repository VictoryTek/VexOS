# A sops-nix secret decrypts on a booted VexOS system with an age key derived
# from the host's SSH key (docs/adr/0007-no-personal-data-and-sops-secrets.md).
{ pkgs, vexos }:
let
  # A throwaway host key and a secrets file encrypted to it. The key exists
  # only for this test and protects nothing.
  fixture =
    pkgs.runCommand "vexos-secrets-fixture"
      {
        nativeBuildInputs = with pkgs; [
          openssh
          ssh-to-age
          sops
        ];
      }
      ''
        mkdir $out
        ssh-keygen -q -t ed25519 -N "" -C "" -f $out/ssh_host_ed25519_key
        recipient="$(ssh-to-age -i $out/ssh_host_ed25519_key.pub)"
        printf 'test: s3cret-value\n' > plain.yaml
        sops --encrypt --age "$recipient" --input-type yaml --output-type yaml plain.yaml > $out/secrets.yaml
      '';
in
pkgs.testers.runNixOSTest {
  name = "vexos-secrets";

  nodes.machine = {
    imports = vexos.vexosModules {
      hardware = ../stub-hardware.nix;
      state = builtins.fromJSON (builtins.readFile ../fixtures/desktop-qemu/vexos.json);
    };

    environment.etc."ssh/ssh_host_ed25519_key" = {
      source = "${fixture}/ssh_host_ed25519_key";
      mode = "0600";
    };
    sops.defaultSopsFile = "${fixture}/secrets.yaml";
    sops.secrets.test = { };
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    with subtest("the secret is decrypted for root only"):
        assert machine.succeed("cat /run/secrets/test").strip() == "s3cret-value"
        assert machine.succeed("stat -c '%U %a' /run/secrets/test").strip() == "root 400"
  '';
}
