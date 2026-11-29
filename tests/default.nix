# SPDX-License-Identifier: MIT
#
# The flake's checks: builds of the fixtures and of a pinned real-world
# project from their lockfiles, each run; the contract checks
# (`conformance-*`) that can run in the sandbox; and the command with its
# unit tests. The CI jobs conformance-relock, conformance-rebuild and
# conformance-offline run the contract checks that need the network or
# Nix itself (tests/cli.sh and .github/workflows/check.yml).
{
  pkgs,
  overlay,
  library,
}:
let
  pkgs' = pkgs.extend overlay;
  inherit (pkgs') lib runCommand;
  build = pkgs'.swiftpm-purifier.buildSwiftPMProject;

  # An executable and a library, with two dependencies from git and a
  # test target.
  hello = build { src = ./fixtures/hello; };

  # A package with a dependency by path inside its source, which has a
  # dependency from git of its own.
  paths = build { src = ./fixtures/paths; };

  # A macro, which builds against swift-syntax.
  macro = build { src = ./fixtures/macro; };

  # A binary target from an artifact bundle, whose Linux executable a
  # prebuild command runs before each build.
  binary = build { src = ./fixtures/binary; };

  # vapor/toolbox at 20.0.2, a real-world project. Its repository commits
  # Package.resolved and no purifier lockfile, so the lockfile lies outside
  # its source. The source is fetched at evaluation, so the builder reads its
  # manifests and pins without import-from-derivation.
  toolbox = build {
    src = builtins.fetchTree {
      type = "github";
      owner = "vapor";
      repo = "toolbox";
      rev = "9046ddadc17ac8400e1923a2db3bdca054172874";
      narHash = "sha256-iChpUR0aH0Rq4bQtd09O1O/eMgrXw4FlaHGZv58TP5k=";
    };
    lockFile = ./projects/toolbox/swiftpm-purifier.lock.json;
  };

  # Runs a command and compares what it prints.
  prints =
    name: command: expected:
    runCommand name { inherit expected; } ''
      ${command} > actual
      printf '%s\n' "$expected" > expected-file
      if ! diff -u expected-file actual; then
        exit 1
      fi
      touch $out
    '';

  # A lockfile with its contentHash computed as the lock run computes it.
  rehash =
    lock:
    lock
    // {
      contentHash = builtins.convertHash {
        hash = builtins.hashString "sha256" (builtins.toJSON (builtins.removeAttrs lock [ "contentHash" ]));
        hashAlgo = "sha256";
        toHashFormat = "sri";
      };
    };
  helloLock = builtins.fromJSON (builtins.readFile ./fixtures/hello/swiftpm-purifier.lock.json);
  lockFileOf = lock: builtins.toFile "swiftpm-purifier.lock.json" (builtins.toJSON lock);
  # The hello fixture built with `lock` as its lockfile.
  helloWith =
    lock:
    build {
      src = ./fixtures/hello;
      lockFile = lockFileOf lock;
    };
  refuses = project: !(builtins.tryEval project.project.drvPath).success;

  # Whether lock.nix reads the hello lockfile with its version set to
  # `version`.
  readsVersion =
    version:
    (import ../lib-overlays/default/lock.nix {
      src = ./fixtures/hello;
      lockFile = lockFileOf (
        rehash (
          helloLock
          // {
            inherit version;
          }
          // lib.optionalAttrs (version == 5) {
            nativeSDK = builtins.fromJSON (builtins.readFile ../pkgs/cli/fixtures/native553/sdk-identity.json);
          }
        )
      );
    }).lock.problems == [ ];

  # The hello fixture without its purifier lockfile, and without
  # Package.resolved, the lockfile of SwiftPM itself. conformance-external
  # gives both from outside the source.
  helloSourceOnly = builtins.path {
    path = ./fixtures/hello;
    name = "hello";
    filter =
      path: type:
      !(builtins.elem (baseNameOf path) [
        "swiftpm-purifier.lock.json"
        "Package.resolved"
      ]);
  };

  helloRead = library.readLock { src = ./fixtures/hello; };
in
{
  dependencies-v3-codec = (import ./dependencies-v3.nix { inherit pkgs; }).test;
  workspace-v4-path-codec = (import ./workspace-v4-path.nix { inherit pkgs; }).test;
  workspace-v5-location-codec = (import ./workspace-v5-location.nix { inherit pkgs; }).test;
  module-install-layouts = import ./module-layout.nix { inherit pkgs; };
  swift-sdk-store-environment = import ./swift-sdk-store-environment.nix {
    inherit pkgs;
    environment = (pkgs'.swiftpm-purifier.cli.override { runtimeMode = "sdk"; }).nativeEnvironment;
  };
  workspace-v7-store-fixtures = import ./workspace-v7-store-fixtures.nix { inherit pkgs; };
  workspace-v7-store-codec = import ./workspace-v7-store-codec.nix { inherit pkgs; };
  native-projections = import ./native-projections.nix {
    inherit pkgs;
    build = build;
  };
  fixture-hello =
    prints "fixture-hello" "${lib.getExe hello.packages.hello} Nix Swift Nix"
      "Hello, Nix!\nHello, Swift!";

  fixture-paths = prints "fixture-paths" (lib.getExe paths.packages.paths) "NIX SWIFT";

  fixture-macro = prints "fixture-macro" (lib.getExe macro.packages.macro) "6 * 7 = 42";

  fixture-binary =
    prints "fixture-binary" (lib.getExe binary.packages.binary)
      "built with a prebuild command from a binary target";

  # The executable of the artifact bundle for this platform runs, patched
  # on Linux.
  fixture-binary-artifact =
    prints "fixture-binary-artifact"
      "${binary.tree}/.build/artifacts/binary/SwiftLintBinary/SwiftLintBinary.artifactbundle/${
        if pkgs'.stdenv.hostPlatform.isDarwin then
          "macos"
        else if pkgs'.stdenv.hostPlatform.isAarch64 then
          "linux/arm64"
        else
          "linux/amd64"
      }/swiftlint version"
      "0.65.1";

  # The executable of vapor/toolbox runs.
  project-toolbox = runCommand "project-toolbox" { nativeBuildInputs = [ pkgs'.git ]; } ''
    ${lib.getExe toolbox.packages.vapor} --help > help
    grep -q 'OVERVIEW' help
    touch $out
  '';

  # The release of the hello fixture is its source archive, which is also
  # the package of its automatic library product: the manifest under one
  # top-level directory, and no build state.
  fixture-hello-release =
    runCommand "fixture-hello-release" { nativeBuildInputs = [ pkgs'.unzip ]; }
      ''
        test ${hello.packages.Greeting} = ${hello.release}
        unzip -l ${hello.release} | grep -q ' hello/Package.swift$'
        if unzip -l ${hello.release} | grep -qE ' hello/(\.build|Packages)/'; then exit 1; fi
        touch $out
      '';

  # A package written for callPackage takes the builder by name, and the
  # builder takes its own packages by name too, so `override` replaces them.
  consumer-package =
    let
      consumer =
        { swiftpm-purifier }:
        (swiftpm-purifier.buildSwiftPMProject { src = ./fixtures/hello; }).packages.hello;
      overridden = pkgs'.swiftpm-purifier.buildSwiftPMProject.override {
        fetchurl = args: pkgs'.fetchurl args;
      };
    in
    assert (pkgs'.callPackage consumer { }).drvPath == hello.packages.hello.drvPath;
    assert
      (overridden { src = ./fixtures/hello; }).packages.hello.drvPath == hello.packages.hello.drvPath;
    runCommand "consumer-package" { } "touch $out";

  # `fetches` lists the entries the build fetches.
  fixture-hello-fetches =
    assert
      map (entry: entry.path) hello.fetches == [
        "Packages/swift-argument-parser"
        "Packages/swift-collections"
      ];
    runCommand "fixture-hello-fetches" { } "touch $out";

  # A lockfile older than the project stops the build at evaluation: here
  # it records swift-collections at a revision Package.resolved has moved
  # away from.
  conformance-stale =
    assert refuses (
      helloWith (
        rehash (
          helloLock
          // {
            pins = helloLock.pins // {
              swift-collections = helloLock.pins.swift-collections // {
                revision = lib.strings.replicate 40 "0";
              };
            };
          }
        )
      )
    );
    runCommand "conformance-stale" { } "touch $out";

  # A lockfile whose hash of a pin was changed stops the build at
  # evaluation, because it no longer matches its contentHash.
  conformance-tampered =
    assert refuses (
      helloWith (
        helloLock
        // {
          pins = helloLock.pins // {
            swift-collections = helloLock.pins.swift-collections // {
              hash = "sha256-" + lib.strings.replicate 43 "A" + "=";
            };
          };
        }
      )
    );
    runCommand "conformance-tampered" { } "touch $out";

  # A lockfile without the record of a pin of Package.resolved stops the
  # build at evaluation.
  conformance-missing =
    assert refuses (
      helloWith (
        rehash (helloLock // { pins = builtins.removeAttrs helloLock.pins [ "swift-collections" ]; })
      )
    );
    runCommand "conformance-missing" { } "touch $out";

  # A lockfile without one of its fields stops the build at evaluation.
  conformance-malformed =
    assert refuses (helloWith (rehash (builtins.removeAttrs helloLock [ "binaryTargets" ])));
    runCommand "conformance-malformed" { } "touch $out";

  # A source that holds neither the purifier lockfile nor Package.resolved,
  # the lockfile of SwiftPM itself, builds from both kept outside it.
  conformance-external =
    let
      external = build {
        src = helloSourceOnly;
        lockFile = ./fixtures/hello/swiftpm-purifier.lock.json;
        packageResolved = ./fixtures/hello/Package.resolved;
      };
      # A copy of Package.resolved outside the source replaces the one in it.
      replaced = build {
        src = ./fixtures/hello;
        packageResolved = ./fixtures/hello/Package.resolved;
      };
    in
    assert replaced.packages.hello.drvPath == hello.packages.hello.drvPath;
    prints "conformance-external" "${lib.getExe external.packages.hello} Nix" "Hello, Nix!";

  # readLock gives the lock in memory of the purifier contract, whose
  # entries are what the build fetches.
  read-lock =
    assert helloRead.purifier == "swiftpm-purifier";
    assert helloRead.problems == [ ];
    assert helloRead.entries == hello.fetches;
    assert
      builtins.attrNames helloRead.outputs == [
        "Greeting"
        "hello"
      ];
    runCommand "read-lock" { } "touch $out";

  # The swiftpm-purifier command, with its unit tests run in the build,
  # and the toolchain around it.
  inherit (pkgs'.swiftpm-purifier) cli toolchain;

  # lock.nix reads the version it supports and rejects any other.
  lock-version =
    assert readsVersion (import ../lib-overlays/default/lock-version.nix);
    assert readsVersion 4;
    assert !(readsVersion 0);
    runCommand "lock-version" { } "touch $out";
}
# The test target of the hello fixture, run in the sandbox. SwiftPM on macOS
# runs XCTest tests only through the xctest of Xcode, which nixpkgs does not
# have, so they run on Linux.
// lib.optionalAttrs (!pkgs'.stdenv.hostPlatform.isDarwin) {
  fixture-hello-tests = hello.tests;
}
// lib.optionalAttrs (pkgs'.stdenv.hostPlatform.system == "x86_64-linux") {
  swift-linux-header-profile = import ./swift-linux-header-profile.nix { inherit pkgs; };
}
