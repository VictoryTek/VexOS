# The ChatGPT desktop app (with Codex) from OpenAI's official .deb: it has no
# nixpkgs package, Flatpak or AppImage, and it is unfree. The apt repository
# keeps versioned files, unlike the "latest" download URLs. `version` and `hash`
# are bumped by .github/workflows/update-chatgpt-desktop-weekly.yml, which reads
# them from the repository's Packages index (docs/adr/0034-development.md).
{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  makeWrapper,
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  cairo,
  cups,
  dbus,
  expat,
  gdk-pixbuf,
  glib,
  gtk3,
  libdrm,
  libglvnd,
  libnotify,
  libpulseaudio,
  libusb1,
  libxkbcommon,
  mesa,
  nspr,
  nss,
  openssl,
  pango,
  systemdLibs,
  tpm2-tss,
  vulkan-loader,
  xdg-utils,
  xz,
  zlib,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxrandr,
}:

stdenv.mkDerivation rec {
  pname = "chatgpt-desktop";
  version = "26.1218.151242";

  src = fetchurl {
    url = "https://persistent.oaistatic.com/codex-app-prod/linux/deb/pool/main/c/chatgpt/chatgpt_${version}_amd64.deb";
    hash = "sha256-NRQA3yY88sfuNZC4qz+c8Nu9gbzc9mUGlEERRDm13Nk=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    makeWrapper
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    cairo
    cups.lib
    dbus.lib
    expat
    gdk-pixbuf
    glib
    gtk3
    libdrm
    libglvnd
    libnotify
    libpulseaudio
    libusb1
    libxkbcommon
    mesa
    nspr
    nss
    openssl
    pango
    systemdLibs
    tpm2-tss
    vulkan-loader
    xz
    zlib
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxrandr
  ];

  # Libraries Electron/Chromium load with dlopen() at run time; autoPatchelfHook
  # cannot see those, so they go on the RPATH explicitly.
  runtimeDependencies = [
    libglvnd
    libnotify
    libpulseaudio
    libxkbcommon
    systemdLibs
    vulkan-loader
  ];

  # The bundled Qt shims (libqt5_shim.so, libqt6_shim.so) are dlopened optionally
  # for native file dialogs; Chromium falls back to GTK if they cannot load.
  autoPatchelfIgnoreMissingDeps = [
    "libQt5Core.so.5"
    "libQt5Gui.so.5"
    "libQt5Widgets.so.5"
    "libQt6Core.so.6"
    "libQt6Gui.so.6"
    "libQt6Widgets.so.6"
  ];

  dontConfigure = true;
  dontBuild = true;
  dontWrapQtApps = true;
  # ~1.8 GB of binaries: stripping is slow and the Electron/Codex binaries do not need it.
  dontStrip = true;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb -x "$src" .
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib" "$out/bin" "$out/share/applications" "$out/share/pixmaps"
    cp -r usr/lib/chatgpt "$out/lib/chatgpt"

    # Node addons ship musl-libc prebuilds next to the glibc ones (node-hid,
    # serialport). Their loader picks the glibc build here, and musl's libc does not
    # exist on NixOS, so they would only fail autoPatchelfHook.
    find "$out/lib/chatgpt" -iname '*musl*' -prune -exec rm -rf {} +

    # Call the Electron binary directly (the upstream codex-launcher is just a
    # /bin/sh exec of it). xdg-utils is a declared dependency of the .deb.
    makeWrapper "$out/lib/chatgpt/ChatGPT" "$out/bin/chatgpt" \
      --prefix PATH : ${lib.makeBinPath [ xdg-utils ]}

    install -Dm644 usr/share/pixmaps/chatgpt.png "$out/share/pixmaps/chatgpt.png"

    # Upstream's .desktop claims http/https and several document types, which would
    # make this app a candidate default browser/office handler. Keep only the codex://
    # scheme it needs for sign-in and deep links.
    sed -E 's|^MimeType=.*|MimeType=x-scheme-handler/codex;|' \
      usr/share/applications/chatgpt.desktop \
      > "$out/share/applications/chatgpt.desktop"

    runHook postInstall
  '';

  # Bundled libEGL.so, libGLESv2.so, libvk_swiftshader.so, libvulkan.so.1 live next
  # to the binary; let autoPatchelfHook resolve against them.
  preFixup = ''
    addAutoPatchelfSearchPath "$out/lib/chatgpt"
  '';

  meta = {
    description = "ChatGPT desktop app for Linux, with Codex (official preview build)";
    homepage = "https://developers.openai.com/codex/app";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    maintainers = [ ];
    mainProgram = "chatgpt";
  };
}
