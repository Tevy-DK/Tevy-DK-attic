{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  addDriverRunpath,
  # Libraries the five binaries link directly.
  acl,
  alsa-lib,
  dav1d,
  glib,
  libjpeg_turbo,
  # Libraries loaded at runtime with dlopen(), so they never show up as
  # DT_NEEDED entries that autoPatchelfHook could resolve.
  libGL,
  libx11,
  libxcb,
  libxcursor,
  libxi,
  libxkbcommon,
  libxrandr,
  vulkan-loader,
  wayland,
  # External commands Bennu runs from PATH.  7z, ffmpeg, poppler,
  # LibreOffice and git are optional and left to the user.
  fontconfig,
  libnotify,
  libsecret,
  wl-clipboard,
  xdg-utils,
}:

let
  runtimeLibraries = [
    libGL
    libx11
    libxcb
    libxcursor
    libxi
    libxkbcommon
    libxrandr
    vulkan-loader
    wayland
    addDriverRunpath.driverLink
  ];

  runtimeTools = [
    fontconfig
    glib
    libnotify
    libsecret
    wl-clipboard
    xdg-utils
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "bennu";
  version = "0.6.1";

  # Upstream publishes x86_64 Linux assets only (tarball, deb, rpm), so
  # meta.platforms is restricted below.
  src = fetchurl {
    url = "https://github.com/nsjsv/Bennu/releases/download/v${finalAttrs.version}/bennu-${finalAttrs.version}-x86_64.tar.xz";
    hash = "sha256-oL/Rtc6JFcH2QMBbcoshA+jhpBy++5i7P+FfMWMtdEE=";
  };

  sourceRoot = "bennu-${finalAttrs.version}-x86_64";

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];

  buildInputs = [
    acl
    alsa-lib
    dav1d
    glib
    # The decoder in the release tarball was built against the libjpeg v8
    # ABI (`libjpeg.so.8`, `LIBJPEG_8.0`).  nixpkgs defaults to the 6.2 ABI,
    # so build the same library with the v8 compatibility API.
    (libjpeg_turbo.override { enableJpeg8 = true; })
    stdenv.cc.cc.lib
  ];

  # Loaded with dlopen() by wgpu and the file chooser; an RPATH reaches the
  # dynamic loader without leaking LD_LIBRARY_PATH into every program Bennu
  # starts.
  runtimeDependencies = runtimeLibraries;

  dontBuild = true;

  installPhase = ''
    runHook preInstall

    # The payload is the same FHS tree as the deb/rpm (install-payload.sh),
    # only the prefix changes.
    mkdir -p "$out"
    cp -r usr/. "$out/"

    # The service files carry /usr paths from the package builds; point them
    # into the store instead.
    substituteInPlace "$out/share/dbus-1/services/io.github.nsjsv.Bennu.service" \
      --replace-fail /usr/bin/bennu "$out/bin/bennu"
    substituteInPlace \
      "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.bennu.service" \
      "$out/lib/systemd/user/bennu-portal.service" \
      --replace-fail /usr/bin/bennu-portal "$out/bin/bennu-portal"
    substituteInPlace "$out/lib/systemd/user/bennu-search.service" \
      --replace-fail /usr/lib/bennu/bennu-searchd "$out/lib/bennu/bennu-searchd"
    if grep -rn /usr/ "$out/share/dbus-1" "$out/lib/systemd"; then
      echo "service files still point into /usr" >&2
      exit 1
    fi

    runHook postInstall
  '';

  postFixup = ''
    for program in bennu bennu-portal; do
      wrapProgram "$out/bin/$program" \
        --suffix PATH : "${lib.makeBinPath runtimeTools}"
    done
  '';

  meta = {
    description = "Multi-column file manager for Linux written in Rust";
    longDescription = ''
      Bennu is a native Linux file manager built around multi-column
      browsing, background file operations, indexed search and content
      previews.  This package repackages the upstream x86_64 release
      tarball, including its search daemon, portal backend and sandboxed
      decoder helper.
    '';
    homepage = "https://github.com/nsjsv/Bennu";
    downloadPage = "https://github.com/nsjsv/Bennu/releases";
    changelog = "https://github.com/nsjsv/Bennu/releases";
    license = with lib.licenses; [
      gpl3Plus
      mit
      isc
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "bennu";
  };
})
