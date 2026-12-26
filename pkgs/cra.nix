{
  pkgs,
  stdenv,
  lib,
}:
let
  version = "1.0.5";
in
stdenv.mkDerivation {
  pname = "cra";
  inherit version;

  src = pkgs.fetchurl {
    url =
      if stdenv.hostPlatform.isAarch64 then
        "https://github.com/crabrowser/cra/releases/download/v${version}/Cra.dmg"
      else
        "https://github.com/crabrowser/cra/releases/download/v${version}/Cra-Intel.dmg";
    sha256 =
      if stdenv.hostPlatform.isAarch64 then
        "11clk93pyxn6ppisq35pp0pl7ahayq209w1mkl85x802v9apimhw"
      else
        "0rka0dfs2kd2gyr0bgg843v750vwlagyy1p6pvnjbyh41arjcjj7";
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
