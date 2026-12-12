{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  asar,
  autoPatchelfHook,
  patchelf,
  makeWrapper,
  addDriverRunpath,
  python3,
  bash,
  # Electron / Chromium runtime libraries.  The executable links these
  # directly, so they belong in buildInputs for autoPatchelfHook.
  alsa-lib,
  at-spi2-atk,
  at-spi2-core,
  atk,
  cairo,
  cups,
  dbus,
  expat,
  gdk-pixbuf,
  glib,
  gtk3,
  libdrm,
  libgbm,
  libgcc,
  libglvnd,
  libx11,
  libxcb,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxkbcommon,
  libxrandr,
  libxrender,
  libxscrnsaver,
  libxtst,
  nspr,
  nss,
  pango,
  udev,
  # Runtime helpers.
  fontconfig,
  freetype,
  libnotify,
  libpulseaudio,
  libsecret,
  xdg-utils,
  gsettings-desktop-schemas,
  hicolor-icon-theme,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "balena-etcher";
  version = "2.1.12";

  # Upstream publishes a Debian package for amd64 only: there is no arm64
  # Linux build, so meta.platforms is restricted below.
  src = fetchurl {
    url = "https://github.com/balena-io/etcher/releases/download/v${finalAttrs.version}/balena-etcher_${finalAttrs.version}_amd64.deb";
    hash = "sha256-EhDdTHCHRuF2BXXwxlz6YAvENadZRxFl7ajDbjCLRik=";
  };

  nativeBuildInputs = [
    dpkg
    asar
    autoPatchelfHook
    patchelf
    makeWrapper
    addDriverRunpath
    python3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    at-spi2-core
    atk
    cairo
    cups
    dbus
    expat
    gdk-pixbuf
    glib
    gtk3
    libdrm
    libgbm
    libgcc
    libx11
    libxcb
    libxcomposite
    libxcursor
    libxdamage
    libxext
    libxfixes
    libxi
    libxkbcommon
    libxrandr
    libxrender
    libxscrnsaver
    libxtst
    nspr
    nss
    pango
    udev
    fontconfig
    freetype
    libnotify
    libpulseaudio
    libsecret
    stdenv.cc.cc.lib
    bash
  ];

  # etcher-util is a pkg-packed Node application: its appended payload encodes
  # absolute byte offsets.  Stripping rewrites the ELF and drops that payload,
  # so the sidecar dies with "Pkg: Error reading from file." and Etcher shows
  # "Failed to start the flasher sidecar process" when a source is opened.
  stripExclude = [ "etcher-util" ];

  # Run autoPatchelfHook manually so the sidecar can be patched afterwards.
  dontAutoPatchelf = true;

  unpackPhase = ''
    runHook preUnpack
    # dpkg-deb --extract tries to preserve the setuid bit on chrome-sandbox,
    # which the Nix build sandbox refuses.  Drop special permission bits; the
    # binary is removed from the output below anyway.
    dpkg-deb --fsys-tarfile "$src" | tar -x --no-same-owner --no-same-permissions
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib"
    cp -a usr/lib/balena-etcher "$out/lib/balena-etcher"

    # 2.1.12 renamed the Linux executable from `balena-etcher` to `etcher`.
    # electron-builder also leaves absolute symlinks into its build directory;
    # remove both, since they point at a path that does not exist on NixOS.
    rm -f "$out/lib/balena-etcher/balenaEtcher" \
      "$out/lib/balena-etcher/balena-etcher"

    # The Debian postinst makes chrome-sandbox setuid root.  A Nix store path
    # cannot carry that mode, and Chromium aborts when the helper exists but is
    # not usable instead of falling back to its namespace sandbox.  Removing
    # the helper keeps the sandbox enabled through unprivileged user namespaces
    # (available on NixOS) without passing --no-sandbox.
    rm -f "$out/lib/balena-etcher/chrome-sandbox"

    # The renderer bundle hardcodes Debian paths for privilege elevation and
    # the shell.  Use the setuid pkexec wrapper NixOS installs (the pkexec from
    # the polkit package is not setuid) and the store's bash instead.
    mkdir asar
    ${asar}/bin/asar extract "$out/lib/balena-etcher/resources/app.asar" asar
    substituteInPlace asar/.webpack/renderer/main_window/index.js \
      --replace-fail '["/usr/bin/kdesudo","/usr/bin/pkexec"]' \
      '[process.env.ETCHER_PKEXEC||"/run/wrappers/bin/pkexec","/usr/bin/kdesudo","/usr/bin/pkexec"]' \
      --replace-fail 'n.push("/bin/bash")' \
      "n.push(\"${bash}/bin/bash\")"
    rm -rf \
      "$out/lib/balena-etcher/resources/app.asar" \
      "$out/lib/balena-etcher/resources/app.asar.unpacked"
    ${asar}/bin/asar pack asar "$out/lib/balena-etcher/resources/app.asar" \
      --unpack-dir .webpack/renderer/native_modules/prebuilds
    rm -rf asar

    # Chromium dlopens libEGL rather than linking it, so the loader cannot use
    # the executable's RUNPATH for it.  libglvnd provides the dispatch library
    # and /run/opengl-driver/lib the Mesa vendor drivers.
    makeWrapper "$out/lib/balena-etcher/etcher" "$out/bin/balena-etcher" \
      --prefix LD_LIBRARY_PATH : "${
        lib.makeLibraryPath [
          libglvnd
          addDriverRunpath.driverLink
        ]
      }" \
      --prefix PATH : "${lib.makeBinPath [ xdg-utils ]}"

    install -Dm644 usr/share/applications/balena-etcher.desktop \
      "$out/share/applications/balena-etcher.desktop"
    install -Dm644 usr/share/pixmaps/balena-etcher.png \
      "$out/share/pixmaps/balena-etcher.png"

    runHook postInstall
  '';

  postFixup = ''
        # autoPatchelfHook normally runs here; invoke it explicitly so the sidecar
        # can be handled afterwards.  The native addons under app.asar.unpacked
        # are ordinary ELFs and get patched by it.
        #
        # The sidecar is a pkg-packed Node executable: its payload offsets are
        # baked into the binary, so every byte patchelf inserts invalidates them
        # and the sidecar dies on startup ("Pkg: Error reading from file.",
        # a SyntaxError, or SIGSEGV).  Keep it out of autoPatchelf's tree, patch
        # it in two passes, and repair the encoded offsets after each pass.
        # Patching interpreter and RPATH in one call corrupts the layout, so they
        # go separately and RPATH goes first.
        sidecar_out="$out/lib/balena-etcher/resources/etcher-util"
        sidecar="$NIX_BUILD_TOP/etcher-util"
        mv "$sidecar_out" "$sidecar"

        autoPatchelf "$out"

        repair_payload_offsets() {
          local delta=$1 before=$2
          ${python3}/bin/python3 - "$sidecar" "$delta" "$before" <<'PY'
    import re
    import sys

    path, delta, original = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    if delta == 0:
        sys.exit(0)
    data = bytearray(open(path, "rb").read())
    runs = [
        (m.start(), m.end(), int(m.group()))
        for m in re.finditer(rb"(?<![0-9])[0-9]{4,}(?![0-9])", data)
    ]
    found = []
    for i, (s1, e1, a) in enumerate(runs):
        for s2, e2, b in runs[i + 1 : i + 6]:
            if s2 - s1 > 600:
                break
            if a + b >= original:
                continue
            for s3, e3, c in runs[i + 2 : i + 7]:
                if s3 - s1 > 600:
                    break
                if a + b != c:
                    continue
                for s4, e4, d in runs[i + 3 : i + 8]:
                    if s4 - s1 > 600:
                        break
                    if c + d == original:
                        found.append((s1, e1, s3, e3, a, c))
    if len(found) != 1:
        sys.exit(f"payload offsets: expected 1 match, found {len(found)}")
    s1, e1, s3, e3, a, c = found[0]
    for start, end, value in ((s1, e1, a), (s3, e3, c)):
        old = data[start:end]
        new = str(value + delta).encode()
        if len(new) > len(old):
            sys.exit("payload offsets: no room to grow the encoded value")
        data[start:end] = new.rjust(len(old), b"0")
    open(path, "wb").write(data)
    PY
        }

        before=$(stat -c %s "$sidecar")
        patchelf --force-rpath \
          --set-rpath "${
            lib.makeLibraryPath [
              stdenv.cc.libc
              stdenv.cc.cc.lib
              libgcc
              udev
            ]
          }" \
          "$sidecar"
        repair_payload_offsets "$(($(stat -c %s "$sidecar") - before))" "$before"

        before=$(stat -c %s "$sidecar")
        patchelf --set-interpreter ${stdenv.cc.bintools.dynamicLinker} "$sidecar"
        repair_payload_offsets "$(($(stat -c %s "$sidecar") - before))" "$before"

        mv "$sidecar" "$sidecar_out"
  '';

  meta = {
    description = "Flash OS images to SD cards and USB drives, safely and easily";
    longDescription = ''
      balenaEtcher is an image flasher built with web technologies.  This
      package repackages the upstream Debian build for NixOS.
    '';
    homepage = "https://github.com/balena-io/etcher";
    license = lib.licenses.asl20;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "balena-etcher";
    maintainers = [ ];
  };
})
