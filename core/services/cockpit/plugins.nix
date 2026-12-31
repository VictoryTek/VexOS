# The 45Drives Cockpit plugins, which nixpkgs does not package
# (docs/adr/0017-service-catalog.md). All are static pages that run programs on
# the host; `cockpitPath` puts those programs on the Cockpit session's PATH.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  fetchurl,
  dpkg,
  acl,
  attr,
  file,
  inotify-tools,
  nfs-utils,
  openssh,
  psmisc,
  runtimeShell,
  samba,
  zip,
}:
let
  plugin =
    {
      pname,
      version,
      cockpitPath,
      ...
    }@args:
    stdenvNoCC.mkDerivation (
      removeAttrs args [ "cockpitPath" ]
      // {
        dontConfigure = true;
        dontBuild = true;
        passthru = { inherit cockpitPath; };
        meta = {
          description = "${pname}, a Cockpit plugin by 45Drives";
          homepage = "https://github.com/45Drives/${pname}";
          license = lib.licenses.gpl3Only;
          platforms = lib.platforms.linux;
        };
      }
    );

  # The pages upstream builds, taken from its Debian package: building them
  # needs its whole JavaScript workspace and the network.
  prebuilt =
    {
      name,
      version,
      tag,
      deb,
      hash,
      cockpitPath,
    }:
    plugin {
      pname = "cockpit-${name}";
      inherit version cockpitPath;
      src = fetchurl {
        url = "https://github.com/45Drives/cockpit-${name}/releases/download/${tag}/${deb}";
        inherit hash;
      };
      nativeBuildInputs = [ dpkg ];
      unpackPhase = "dpkg-deb -x $src .";
      installPhase = ''
        mkdir -p $out/share/cockpit
        cp -r usr/share/cockpit/${name} $out/share/cockpit/
      '';
    };
in
[
  (plugin rec {
    pname = "cockpit-navigator";
    version = "0.5.14";
    src = fetchFromGitHub {
      owner = "45Drives";
      repo = pname;
      tag = "v${version}-1";
      hash = "sha256-5OY9mcBCk+t1EpuE/aGx8bVjrjuhQiSlo92SfO5z3ug=";
    };
    # The page runs bash, and its own scripts, by the paths other distributions
    # install to.
    installPhase = ''
      mkdir -p $out/share/cockpit
      cp -r navigator $out/share/cockpit/
      substituteInPlace $out/share/cockpit/navigator/components/NavContextMenu.js \
        --replace-fail "'/bin/bash'" "'${runtimeShell}'"
      grep -rlF /usr/share/cockpit/navigator $out | xargs sed -i "s|/usr/share/cockpit/navigator|$out/share/cockpit/navigator|g"
    '';
    cockpitPath = [
      file
      inotify-tools
      zip
    ];
  })
  (prebuilt {
    name = "file-sharing";
    version = "4.6.4";
    tag = "v4.6.4";
    deb = "cockpit-file-sharing_4.6.4-1trixie_all.deb";
    hash = "sha256-nxfzq+1TSaxWij+LycVj8q6u4h8/bVB0Ww8YNpGirdk=";
    cockpitPath = [
      attr
      nfs-utils
      samba
    ];
  })
  (prebuilt {
    name = "identities";
    version = "0.1.14";
    tag = "v0.1.14-1";
    deb = "cockpit-identities_0.1.14-1trixie_all.deb";
    hash = "sha256-Mg5mB+KIBgIicXUH/8n5/itGxuK4u4giZUm+9GmC62o=";
    cockpitPath = [
      acl
      attr
      openssh
      psmisc
      samba
    ];
  })
]
