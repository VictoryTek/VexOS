# The PhotoCraft and SolidCraft command-line tools, each with an MCP server
# (`<name>-cli mcp`), from the release tarballs. Their versions are the app
# bundles' in ../craft-apps/pins.json, where `cliHash` is the tarball's hash.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:
let
  pins = lib.importJSON ../craft-apps/pins.json;

  cli =
    {
      name,
      # The release asset's name without version and platform.
      asset,
      # Where the program is in the tarball.
      binary,
      homepage,
    }:
    let
      pin = pins.${name};
      inherit (pin) version;
    in
    stdenv.mkDerivation {
      pname = "${name}-cli";
      inherit version;

      src = fetchurl {
        url = "https://github.com/${pin.owner or "storytold"}/${name}/releases/download/v${version}/${asset}-${version}-linux-x86_64.tar.gz";
        hash = pin.cliHash;
      };

      nativeBuildInputs = [ autoPatchelfHook ];
      buildInputs = [ stdenv.cc.cc.lib ];

      installPhase = ''
        runHook preInstall
        install -Dm755 ${binary} $out/bin/${name}-cli
        runHook postInstall
      '';

      meta = {
        description = "${name} command-line tool and MCP server";
        inherit homepage;
        license = with lib.licenses; [
          mit
          asl20
        ];
        platforms = [ "x86_64-linux" ];
        sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
        mainProgram = "${name}-cli";
      };
    };
in
{
  photocraft-cli = cli {
    name = "photocraft";
    asset = "photocraft";
    binary = "bin/photocraft-cli";
    homepage = "https://github.com/storytold/photocraft";
  };
  solidcraft-cli = cli {
    name = "solidcraft";
    asset = "solidcraft-cli";
    binary = "solidcraft-cli";
    homepage = "https://github.com/tangency-labs/solidcraft";
  };
}
