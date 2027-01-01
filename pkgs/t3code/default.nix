# T3 Code, the desktop app for coding agents, from the official AppImage:
# nixpkgs is several releases behind. `version` and `hash` are bumped by
# .github/workflows/update-t3code-weekly.yml (docs/adr/0034-development.md).
{
  lib,
  appimageTools,
  fetchurl,
}:

let
  pname = "t3code";
  version = "0.1.18";

  src = fetchurl {
    url = "https://github.com/pingdotgg/t3code/releases/download/v${version}/T3-Code-x86_64.AppImage";
    # Upstream's filename carries no version; keep it in the store name so a bumped
    # version with a stale hash fails instead of silently reusing the old download.
    name = "T3-Code-${version}-x86_64.AppImage";
    hash = "sha256-djVZzTKDLRtku+Kf7s/ayzAKS8UbGieU4XfEWPHB9ow=";
  };

  # Pulls the AppImage's own .desktop file and hicolor icon set out at build time so
  # neither has to be hand-authored.
  appimageContents = appimageTools.extract { inherit pname version src; };
in
appimageTools.wrapType2 {
  inherit pname version src;

  extraInstallCommands = ''
    install -m 444 -D ${appimageContents}/t3code.desktop \
      $out/share/applications/t3code.desktop
    substituteInPlace $out/share/applications/t3code.desktop \
      --replace-fail 'Exec=AppRun %U' 'Exec=${pname} %U'

    for size in 16 22 24 32 48 64 128 256 512; do
      install -m 444 -D \
        ${appimageContents}/usr/share/icons/hicolor/''${size}x''${size}/apps/t3code.png \
        $out/share/icons/hicolor/''${size}x''${size}/apps/t3code.png
    done
  '';

  meta = {
    description = "T3 Code — desktop app for coding agents";
    homepage = "https://t3.codes";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    maintainers = [ ];
    mainProgram = "t3code";
  };
}
