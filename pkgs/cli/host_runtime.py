# SPDX-License-Identifier: MIT
"""Observe existing local Swift tools without selecting or realizing a Nix SDK.

Observations are diagnostic data, never an immutable SDK or ABI attestation.
The caller supplies PATH captured before adding purifier management tools.
"""

import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import sys

import bounded_native


class HostRuntimeError(ValueError):
    pass


NAMES = {
    "swift": "swift",
    "swiftc": "swiftc",
    "package": "swift-package",
    "build": "swift-build",
    "test": "swift-test",
    "run": "swift-run",
}


def executable(value, host_path):
    """Keep the lexical invocation path: swiftc may be a dispatch symlink."""
    found = shutil.which(value, path=host_path)
    if found is None:
        return None
    return os.path.abspath(found)


def anchored_environment(environment, invocation_cwd):
    """Keep relative executable settings meaningful after native cwd changes."""
    result = dict(environment)

    def paths(value):
        return os.pathsep.join(
            os.path.abspath(os.path.join(invocation_cwd, entry))
            if not os.path.isabs(entry)
            else entry
            for entry in value.split(os.pathsep)
        )

    result["SWIFTPM_PURIFIER_HOST_PATH"] = paths(
        environment.get("SWIFTPM_PURIFIER_HOST_PATH", environment.get("PATH", ""))
    )
    result["PATH"] = paths(environment.get("PATH", ""))
    originals = {}
    for name in (
        "SWIFT_EXEC",
        "SWIFT_EXEC_MANIFEST",
        "_SWIFT_EXEC_MANIFEST",
        "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
    ):
        value = environment.get(name)
        if value is None:
            continue
        originals[name] = value
        if value and not os.path.isabs(value):
            result[name] = (
                shutil.which(value, path=result["SWIFTPM_PURIFIER_HOST_PATH"])
                if os.sep not in value
                else None
            ) or os.path.abspath(os.path.join(invocation_cwd, value))
    result["SWIFTPM_PURIFIER_ORIGINAL_OVERRIDES"] = json.dumps(originals)
    return result


def discover(host_path, environment):
    if not isinstance(host_path, str):
        raise HostRuntimeError("original host PATH was not captured")
    driver = executable("swift", host_path)
    if driver is None:
        raise HostRuntimeError(
            "no Swift runtime on the original host PATH; install or select your runtime"
        )
    # A toolchain commonly exposes Swift through a symlink. Its siblings are
    # the commands that the native driver itself locates before searching PATH.
    families = [Path(driver).resolve().parent, Path(driver).parent]
    commands = {"swift": driver}
    for role, name in NAMES.items():
        if role == "swift":
            continue
        explicit = environment.get("SWIFT_EXEC") if role == "swiftc" else None
        if explicit:
            selected = executable(explicit, host_path)
        else:
            selected = next(
                (
                    str(directory / name)
                    for directory in families
                    if os.access(directory / name, os.X_OK)
                    and (directory / name).is_file()
                ),
                None,
            )
            selected = selected or executable(name, host_path)
        if selected is not None:
            commands[role] = selected
    overrides = {
        name: environment[name]
        for name in [
            "SWIFT_EXEC",
            "SWIFT_EXEC_MANIFEST",
            "_SWIFT_EXEC_MANIFEST",
            "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
        ]
        if name in environment
    }
    return {"commands": commands, "overrides": overrides}


def build_probe_parser(runtime, environment):
    """Resolve an explicit local pair without changing the selected build driver."""
    dispatcher_key = "SWIFTPM_PURIFIER_BUILD_PROBE_DISPATCHER"
    parser_key = "SWIFTPM_PURIFIER_BUILD_PROBE_SWIFT"
    if dispatcher_key not in environment and parser_key not in environment:
        return None

    dispatcher = environment.get(dispatcher_key, "")
    parser = environment.get(parser_key, "")
    for value in (dispatcher, parser):
        path = Path(value)
        if (
            not path.is_absolute()
            or "\0" in value
            or value.startswith("//")
            or str(path) != value
            or ".." in path.parts
        ):
            raise HostRuntimeError(
                "build probe pair requires two absolute executable paths"
            )
    if dispatcher != runtime["commands"]["swift"]:
        raise HostRuntimeError("build probe dispatcher is not the selected host Swift")
    try:
        dispatcher_target = Path(dispatcher).resolve(strict=True)
        parser_target = Path(parser).resolve(strict=True)
        if not all(
            path.is_file() and os.access(path, os.X_OK)
            for path in (dispatcher_target, parser_target)
        ):
            raise HostRuntimeError("build probe pair requires two executable files")
        if dispatcher_target.samefile(parser_target):
            raise HostRuntimeError(
                "build probe parser must differ from the selected dispatcher"
            )
    except (OSError, RuntimeError) as error:
        raise HostRuntimeError(
            "cannot resolve the configured build probe pair"
        ) from error
    return {"path": parser, "resolved": str(parser_target)}


def observe(runtime, environment, evidence, options=None):
    """Bound actual native probes; do not compare a release against a table."""
    build_parser = (
        build_probe_parser(runtime, environment) if options is not None else None
    )
    evidence = Path(evidence)
    evidence.mkdir()
    (evidence / "logs").mkdir()
    receipt = {
        "complete": False,
        "scope": "Host runtime observation only; no SDK/ABI attestation",
        "commands": [],
    }

    def save():
        (evidence / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")

    def version(role):
        row = {"label": role + "-version"}
        receipt["commands"].append(row)
        result = bounded_native.run_recorded(
            (
                [runtime["commands"]["swift"], "package"]
                if role == "package"
                else [runtime["commands"].get(role, runtime["commands"]["swift"])]
            )
            + ["--version"],
            record=row,
            logs=evidence / "logs",
            save=save,
            cwd=evidence,
            env=environment,
            timeout=20,
            output_limit=1024 * 1024,
        )
        if result.returncode:
            raise HostRuntimeError(
                role
                + " version probe failed: "
                + result.stderr.decode(errors="replace")[-2000:]
            )
        text = result.stdout.decode().strip()
        if not text or len(text.encode()) > 4096:
            raise HostRuntimeError("invalid actual " + role + " version output")
        return text

    compiler = version("swiftc")
    manager = version("package")
    observed = {
        "version": 1,
        "commands": {
            role: {"path": path, "resolved": str(Path(path).resolve())}
            for role, path in runtime["commands"].items()
        },
        "overrides": runtime["overrides"],
        "originalOverrides": json.loads(
            environment.get(
                "SWIFTPM_PURIFIER_ORIGINAL_OVERRIDES", json.dumps(runtime["overrides"])
            )
        ),
        "versions": {"compiler": compiler, "swiftpm": manager},
        "host": {"platform": sys.platform, "machine": platform.machine()},
        "compilerTarget": next(
            (
                line.removeprefix("Target:").strip()
                for line in compiler.splitlines()
                if line.startswith("Target:")
            ),
            None,
        ),
    }
    if build_parser is not None:
        observed["buildOptionParser"] = build_parser
    if options is not None:
        roles = ["package"] + [
            role for role in ("build", "test", "run") if role in runtime["commands"]
        ]
        observed["capabilities"] = {
            role: sorted(
                options(
                    (
                        build_parser["path"]
                        if role == "build" and build_parser is not None
                        else runtime["commands"]["swift"],
                        role,
                    ),
                    "resolve" if role == "package" else None,
                )
            )
            for role in roles
        }
    receipt["complete"] = True
    receipt["observationSha256"] = hashlib.sha256(
        json.dumps(observed, sort_keys=True).encode()
    ).hexdigest()
    save()
    return observed
