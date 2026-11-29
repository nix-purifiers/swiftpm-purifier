# SPDX-License-Identifier: MIT
# Internal renderer, shared with the synthetic executable check.
{
  pkgs,
  name,
  sdk,
  headerProvider,
}:
let
  include = "${headerProvider}/include";
in
assert pkgs.lib.isDerivation sdk && pkgs.lib.isDerivation headerProvider;
pkgs.runCommand name
  {
    passthru = {
      inherit sdk;
      inherit headerProvider;
      profileHost = "x86_64-linux";
    };
  }
  ''
    mkdir -p "$out/bin" "$out/sysroot/usr"
    ln -s ${pkgs.lib.escapeShellArg include} "$out/sysroot/usr/include"
    substitute ${./swift-profile.py} "$out/bin/swift" \
      --replace-fail '@python@' ${pkgs.lib.escapeShellArg (pkgs.lib.getExe pkgs.python3)} \
      --replace-fail '@driver@' ${pkgs.lib.escapeShellArg "${sdk}/bin/swift"} \
      --replace-fail '@include@' ${pkgs.lib.escapeShellArg include}
    chmod +x "$out/bin/swift"
  ''
