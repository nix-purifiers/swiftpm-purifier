# SPDX-License-Identifier: MIT
"""Exercise the real rendered entrypoint using a synthetic executable SDK."""

import json
from pathlib import Path
import subprocess
import sys

wrapper = Path(sys.argv[1])
assert sorted(p.name for p in wrapper.parent.iterdir()) == ["swift"]
sysroot = f"--sysroot={wrapper.parent.parent}/sysroot"
inherited = {"PROFILE_TEST_SENTINEL": "value with spaces"}


def run(arguments, environment):
    return subprocess.run(
        [wrapper, *arguments],
        env={**inherited, **environment},
        check=False,
        capture_output=True,
        timeout=5,
    )


passthrough = [
    [],
    ["--version"],
    ["package", "--version"],
    ["package", "dump-package"],
    ["package", "resolve"],
    ["build", "--version"],
    ["build", "--help"],
    ["build", "-h"],
    ["build", "--show-bin-path"],
    ["-v", "build"],
    ["@leading-options", "build"],
]
for command in passthrough:
    result = run(command, {"SDKROOT": "caller path"})
    assert result.returncode == 0, result.stderr
    assert json.loads(result.stdout) == {
        "argv": command,
        "environment": {
            **inherited,
            "SDKROOT": "caller path",
            "ADDITIONAL_SWIFT_DRIVER_FLAGS": None,
        },
    }

profiled = [
    ["build"],
    ["build", "--jobs", "1"],
    ["build", "-c", "release", "-j", "1", "-v"],
    ["build", "--verbose", "--configuration", "debug", "--jobs", "1"],
    ["build", "--jobs", "00001"],
    ["build", "--jobs", "1024"],
]
for command in profiled:
    result = run(command, {})
    assert result.returncode == 0, result.stderr
    assert json.loads(result.stdout) == {
        "argv": [*command, "-Xswiftc", "-Xcc", "-Xswiftc", sysroot],
        "environment": {
            **inherited,
            "SDKROOT": None,
            "ADDITIONAL_SWIFT_DRIVER_FLAGS": f"-Xcc {sysroot}",
        },
    }


def refused(command, environment):
    result = run(command, environment)
    assert result.returncode != 0 and not result.stdout, (command, result)
    assert b"Swift 6.4.3 Linux header profile:" in result.stderr


for options in [
    ["-Xswiftc", "-sdk"],
    ["--swift-sdk", "other"],
    ["--build-system", "native"],
    ["@flags"],
    ["--", "extra"],
    ["-j", "1", "--jobs", "1"],
    ["--jobs=1"],
    ["-j", "0"],
    ["-j", "1025"],
    ["-j", "٠١"],
    ["-c", "profile"],
    ["-v", "--verbose"],
    ["--show-bin-path", "-c", "release"],
    ["--jobs"],
]:
    refused(["build", *options], {})

for variable in (
    "ADDITIONAL_SWIFT_DRIVER_FLAGS",
    "SDKROOT",
    "CPATH",
    "C_INCLUDE_PATH",
    "CPLUS_INCLUDE_PATH",
    "HEADER_SEARCH_PATHS",
    "SWIFT_EXEC",
    "SWIFT_EXEC_MANIFEST",
    "_SWIFT_EXEC_MANIFEST",
    "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
):
    refused(["build", "-j", "1"], {variable: ""})
