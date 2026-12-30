# sops-nix secrets on a booted VexOS system, decrypted with an age key derived
# from the host's SSH key (docs/adr/0007-no-personal-data-and-sops-secrets.md).
# The notification token and a CIFS credentials file reach their services from
# /run/secrets, and neither is in the system's store paths in plain text.
{ pkgs, vexos }:
let
  # Synthetic values: they protect nothing.
  ntfyToken = "synthetic-ntfy-token-8f3a";
  nasPassword = "synthetic-nas-password-51c9";

  # A throwaway host key and a secrets file encrypted to it. The key exists
  # only for this test.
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
        cat > plain.yaml <<'PLAIN'
        ntfy-token: ${ntfyToken}
        nas-credentials: |
          username=nas
          password=${nasPassword}
        PLAIN
        sops --encrypt --age "$recipient" --input-type yaml --output-type yaml plain.yaml > $out/secrets.yaml
        ! grep -qF -e ${ntfyToken} -e ${nasPassword} $out/secrets.yaml
      '';

  secretPath = name: "/run/secrets/${name}";

  args = {
    hardware = ../stub-hardware.nix;
    state = builtins.fromJSON (builtins.readFile ../fixtures/server-headless/vexos.json) // {
      notify = {
        ntfyUrl = "http://127.0.0.1:8765/topic";
        tokenFile = secretPath "ntfy-token";
      };
      storage.remote = [
        {
          type = "cifs";
          server = "localhost";
          export = "backup";
          mountPoint = "/mnt/nas-backup";
          credentialsFile = secretPath "nas-credentials";
        }
      ];
    };
    # What a machine's local.nix holds.
    extraModules = [
      {
        sops.defaultSopsFile = "${fixture}/secrets.yaml";
        sops.secrets.ntfy-token = { };
        sops.secrets.nas-credentials = { };
      }
    ];
  };

  # The test VM replaces `fileSystems`, so it takes the share's entry from the
  # system the same state builds.
  share = (vexos.mkVexosSystem args).config.fileSystems."/mnt/nas-backup";

  fakeNtfy = pkgs.writeText "fake-ntfy.py" ''
    import http.server

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers["Content-Length"]))
            with open("/tmp/got", "a") as f:
                f.write(f"{self.headers['Authorization']}|{body.decode()}\n")
            self.send_response(200)
            self.end_headers()

    http.server.HTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
  '';
in
pkgs.testers.runNixOSTest (
  { nodes, ... }:
  let
    # Every store path of the booted system: the generated configuration and
    # the encrypted secrets file are in it.
    scan = pkgs.runCommand "vexos-secrets-scan" { } ''
      paths="$(cat ${
        pkgs.closureInfo { rootPaths = [ nodes.machine.system.build.toplevel ]; }
      }/store-paths)"
      # The scan sees the configuration that names the secret.
      grep -rqF 'credentials=${secretPath "nas-credentials"}' $paths
      # 1 is grep's "no match"; 0 is a leak and 2 an incomplete scan.
      found=0
      grep -rlF -e ${ntfyToken} -e ${nasPassword} $paths || found=$?
      if [ "$found" != 1 ]; then
        echo "plaintext secret in the store, or the scan failed" >&2
        exit 1
      fi
      touch $out
    '';
  in
  {
    name = "vexos-secrets";

    nodes.machine = {
      imports = vexos.vexosModules args;

      environment.etc."ssh/ssh_host_ed25519_key" = {
        source = "${fixture}/ssh_host_ed25519_key";
        mode = "0600";
      };

      virtualisation.fileSystems."/mnt/nas-backup" = {
        inherit (share) device fsType options;
      };

      # The file server, on the same machine.
      services.samba = {
        enable = true;
        settings.backup = {
          path = "/srv/backup";
          "valid users" = "nas";
        };
      };
      users.users.nas = {
        isSystemUser = true;
        group = "nas";
      };
      users.groups.nas = { };
      systemd.tmpfiles.rules = [ "d /srv/backup 0755 nas nas -" ];
    };

    testScript = ''
      # ${scan}
      machine.wait_for_unit("multi-user.target")

      with subtest("the secrets are decrypted for root only"):
          assert machine.succeed("cat /run/secrets/ntfy-token") == "${ntfyToken}"
          for name in ["ntfy-token", "nas-credentials"]:
              assert machine.succeed(f"stat -L -c '%U %a' /run/secrets/{name}").strip() == "root 400"

      with subtest("a failed unit's notification carries the token as a bearer header"):
          machine.succeed("systemd-run --unit=fake-ntfy ${pkgs.python3}/bin/python3 ${fakeNtfy}")
          machine.wait_until_succeeds("ss -Hltn | grep -q 8765")
          machine.succeed("systemctl start notify-failure@x.service")
          machine.wait_until_succeeds("grep -q '^Bearer ${ntfyToken}|x failed on ' /tmp/got")

      with subtest("a message starting with @ is posted as text, not read as a file"):
          machine.succeed("vexos-notify '@/etc/hostname'")
          machine.wait_until_succeeds("grep -qxF 'Bearer ${ntfyToken}|@/etc/hostname' /tmp/got")

      with subtest("the CIFS share mounts with the sops credentials file"):
          machine.wait_for_unit("samba-smbd.service")
          machine.succeed("echo from-the-nas > /srv/backup/probe")
          machine.succeed("sed -n 's/^password=//p' /run/secrets/nas-credentials | sed p | smbpasswd -a -s nas")
          assert machine.succeed("cat /mnt/nas-backup/probe").strip() == "from-the-nas"
          assert machine.succeed("findmnt -n -t cifs -o SOURCE /mnt/nas-backup").strip() == "//localhost/backup"
    '';
  }
)
