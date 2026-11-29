# SPDX-License-Identifier: MIT
{ pkgs }:
let
  driver = pkgs.writeScriptBin "swift" ''
    #!${pkgs.lib.getExe pkgs.python3}
    import json
    import os
    import sys
    print(json.dumps({"argv": sys.argv[1:], "environment": {
        key: os.environ.get(key) for key in (
            "ADDITIONAL_SWIFT_DRIVER_FLAGS", "SDKROOT", "PROFILE_TEST_SENTINEL",
        )
    }}))
  '';
  headers = pkgs.runCommand "swift-profile-synthetic-headers" { } ''
    mkdir -p "$out/include"
  '';
  profile = import ../pkgs/swift-sdk/linux-header-profile/render.nix {
    inherit pkgs;
    name = "swift-profile-synthetic-dispatch";
    sdk = driver;
    headerProvider = headers;
  };
in
pkgs.runCommand "swift-linux-header-profile-contract" { } ''
  ${pkgs.lib.getExe pkgs.python3} ${./swift-linux-header-profile.py} ${profile}/bin/swift
  touch "$out"
''
