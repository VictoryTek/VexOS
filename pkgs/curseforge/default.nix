# CurseForge, Overwolf's game mod manager, from its AppImage. nixpkgs has no
# package. The download the website links to is unversioned, so this pins the
# versioned file of the same CDN; the version is in
# https://curseforge.overwolf.com/electron/linux/latest-linux.yml
{
  lib,
  appimageTools,
  fetchurl,
}:
let
  pname = "curseforge";
  version = "1.343.0-46619";

  src = fetchurl {
    url = "https://curseforge.overwolf.com/electron/linux/CurseForge-${version}.AppImage";
    hash = "sha256-l95q9uqgDp71VPCzDPPR2a2/+oZtDAceTGT/b6MFJaI=";
  };

  contents = appimageTools.extract { inherit pname version src; };
in
appimageTools.wrapType2 {
  inherit pname version src;

  extraInstallCommands = ''
    install -Dm444 ${contents}/curseforge.desktop $out/share/applications/curseforge.desktop
    substituteInPlace $out/share/applications/curseforge.desktop \
      --replace-fail 'Exec=AppRun' 'Exec=curseforge'
    cp -r ${contents}/usr/share/icons $out/share/icons
  '';

  meta = {
    description = "Game mod and addon manager";
    homepage = "https://www.curseforge.com/download/app";
    license = lib.licenses.unfree;
    platforms = [ "x86_64-linux" ];
    mainProgram = "curseforge";
  };
}
