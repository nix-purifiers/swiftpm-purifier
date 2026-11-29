#!@python@
"""Build-only Linux header profile for the selected Swift release."""

import os
from pathlib import Path
import re
import sys

DRIVER = "@driver@"
INCLUDE = Path("@include@")
DRIVER_FLAGS = "ADDITIONAL_SWIFT_DRIVER_FLAGS"
CONFLICTS = (
    DRIVER_FLAGS,
    "SDKROOT",
    "CPATH",
    "C_INCLUDE_PATH",
    "CPLUS_INCLUDE_PATH",
    "HEADER_SEARCH_PATHS",
    "SWIFT_EXEC",
    "SWIFT_EXEC_MANIFEST",
    "_SWIFT_EXEC_MANIFEST",
    "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
)
OBSERVATIONS = (["--version"], ["--help"], ["-h"], ["--show-bin-path"])
VALUE_OPTIONS = {
    "-j": "jobs",
    "--jobs": "jobs",
    "-c": "configuration",
    "--configuration": "configuration",
}


def validate_build_options(options):
    seen = set()
    tokens = iter(options)
    for token in tokens:
        if token in ("-v", "--verbose"):
            family = "verbosity"
        else:
            family = VALUE_OPTIONS.get(token)
            value = next(tokens, "")
            if family == "jobs":
                significant = value.lstrip("0")
                valid = (
                    re.fullmatch(r"[0-9]{1,4}", significant)
                    and 1 <= int(significant) <= 1024
                )
            else:
                valid = family == "configuration" and value in ("debug", "release")
            if not valid:
                raise ValueError("expected jobs 1–1024, debug/release, or verbosity")
        if family in seen:
            raise ValueError("repeated build option")
        seen.add(family)


def invocation(arguments, incoming, sysroot):
    command = [DRIVER, *arguments]
    if arguments[:1] != ["build"] or arguments[1:] in OBSERVATIONS:
        return command, incoming
    validate_build_options(arguments[1:])
    conflicts = [name for name in CONFLICTS if name in incoming]
    if conflicts:
        raise ValueError(
            "unset the conflicting environment options: " + ", ".join(conflicts)
        )
    if (sysroot / "usr/include").resolve(strict=True) != INCLUDE:
        raise ValueError("header provider does not match the declared package")
    header_option = "--sysroot=" + str(sysroot)
    environment = dict(incoming)
    environment[DRIVER_FLAGS] = "-Xcc " + header_option
    command.extend(["-Xswiftc", "-Xcc", "-Xswiftc", header_option])
    return command, environment


def main():
    sysroot = Path(__file__).resolve().parent.parent / "sysroot"
    try:
        command, environment = invocation(sys.argv[1:], os.environ, sysroot)
    except (ValueError, OSError) as error:
        sys.exit("Swift 6.4.3 Linux header profile: " + str(error))
    os.execve(DRIVER, command, environment)


if __name__ == "__main__":
    main()
