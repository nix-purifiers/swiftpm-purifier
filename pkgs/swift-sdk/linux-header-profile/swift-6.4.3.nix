# SPDX-License-Identifier: MIT
{
  pkgs,
}:
let
  inherit (pkgs) lib;
  gcc = pkgs.stdenv.cc.cc;
  gccDirectory = "${gcc}/lib/gcc/x86_64-unknown-linux-gnu/${gcc.version}";
  runtimeLibraries = lib.makeLibraryPath [
    gcc.lib
    pkgs.ncurses
    pkgs.sqlite
    pkgs.libxml2_13
    pkgs.curl
    pkgs.libedit
    pkgs.libuuid
    pkgs.zlib
    (import ../../../tests/sdk/swift424/libedit2.nix { inherit pkgs; })
  ];
in
assert pkgs.stdenv.hostPlatform.system == "x86_64-linux";
pkgs.stdenvNoCC.mkDerivation {
  pname = "original-swift-sdk";
  version = "6.4.3";
  src = pkgs.fetchurl {
    name = "swift-6.4.3-RELEASE-ubuntu22.04.tar.gz";
    url = "https://download.swift.org/swift-6.4.3-release/ubuntu2204/swift-6.4.3-RELEASE/swift-6.4.3-RELEASE-ubuntu22.04.tar.gz";
    hash = "sha256-Kkc8taxLXSCUp9aIlxC7FhSYW9xkQ3MgwatwB+fUozs=";
  };
  preUnpack = ''
    archiveDigest=$(sha256sum "$src")
    test "''${archiveDigest%% *}" = "2a473cb5ac4b5d2094a7d6889710bb1614985bdc64437320c1ab7007e7d4a33b"
  '';
  nativeBuildInputs = [
    pkgs.python3
    pkgs.patchelf
  ];
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;
  sdkBash = "${pkgs.bash}/bin/bash";
  sdkPatchelf = "${pkgs.patchelf}/bin/patchelf";
  sdkInterpreter = "${pkgs.glibc}/lib/ld-linux-x86-64.so.2";
  sdkRuntimeLibraries = runtimeLibraries;
  sdkToolPath = lib.makeBinPath [
    pkgs.binutils-unwrapped
    gcc
    pkgs.git
    pkgs.unzip
  ];
  sdkCHeaders = "${pkgs.glibc.dev}/include:${pkgs.linuxHeaders}/include";
  sdkClangArguments = builtins.toJSON [
    "-B${pkgs.glibc}/lib/"
    "-B${gccDirectory}/"
    "-L${gccDirectory}"
    "-L${pkgs.glibc}/lib"
    "-L${gcc.lib}/lib"
    "-Wl,-dynamic-linker,${pkgs.glibc}/lib/ld-linux-x86-64.so.2"
    # Swift's shared libraries need these runtime dependencies transitively.
    "-Wl,--disable-new-dtags"
    "-Wl,-rpath,${runtimeLibraries}"
    "-Wl,-rpath,${pkgs.glibc}/lib"
  ];
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/usr"
    cp -a usr/. "$out/usr/"
    python3 ${./wrap-original.py}
    for sdkDirectory in bin include lib libexec local share; do
      test -d "$out/usr/$sdkDirectory"
      ln -s "usr/$sdkDirectory" "$out/$sdkDirectory"
    done
    runHook postInstall
  '';
  meta.platforms = [ "x86_64-linux" ];
}
