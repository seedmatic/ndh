{
  pkgs,
  stdenv,
  lib,
}:
stdenv.mkDerivation {
  pname = "cra";
  version = "latest";

  src = pkgs.fetchurl {
    url =
      if stdenv.hostPlatform.isAarch64 then
        "https://github.com/crabrowser/cra/releases/latest/download/Cra.dmg"
      else
        "https://github.com/crabrowser/cra/releases/latest/download/Cra-Intel.dmg";
    sha256 =
      if stdenv.hostPlatform.isAarch64 then
        "197ccvxb0s20rd7fpyfwsvryn79y6xxkbgqydfdbb60i0bh6mqd3"
      else
        "1xypnjym4xhlcwad8ijd26i96diz3wgmy6q4dgw8m7mizgfy94fn";
  };

  unpackCmd = ''
    echo "File to unpack: $curSrc"
    if ! [[ "$curSrc" =~ \.dmg$ ]]; then return 1; fi
    mnt=$(mktemp -d -t ci-XXXXXXXXXX)

    function finish {
      echo "Detaching $mnt"
      /usr/bin/hdiutil detach $mnt -force
      rm -rf $mnt
    }
    trap finish EXIT

    echo "Attaching $mnt"
    /usr/bin/hdiutil attach -nobrowse -readonly $src -mountpoint $mnt

    echo "What's in the mount dir?"
    ls -la $mnt/

    echo "Copying contents"
    shopt -s extglob
    DEST="$PWD"
    (cd "$mnt"; cp -a !(Applications) "$DEST/")
  '';
  sourceRoot = ".";
  dontMakeSourcesWritable = true;
  phases = [
    "unpackPhase"
    "installPhase"
  ];
  installPhase = ''
    mkdir -p "$out/Applications"
    cp -a "./Cra.app" "$out/Applications/Cra.app"
  '';

  meta = {
    description = "Cra: an open-source Arc replacement browser for macOS (Chromium engine), with a built-in MCP server for local agents.";
    homepage = "https://github.com/crabrowser/cra";
    platforms = [
      "aarch64-darwin"
      "x86_64-darwin"
    ];
  };
}
