# SPDX-License-Identifier: MIT
{ pkgs }:
assert pkgs.stdenv.hostPlatform.system == "x86_64-linux";
import ./render.nix {
  inherit pkgs;
  name = "swift-6.4.3-linux-header-profile";
  sdk = import ./swift-6.4.3.nix { inherit pkgs; };
  headerProvider = pkgs.glibc.dev;
}
