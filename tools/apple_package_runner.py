"""Run package checks on the host or the single permitted existing iOS Simulator."""

from __future__ import annotations

from functools import lru_cache
import re
import json
import os
from pathlib import Path
import platform
import signal
import subprocess
import tempfile


def swift_testing_counts(text: str) -> tuple[int | None, int]:
    """Count completed Swift Testing runs only. A build or empty filter proves no tests."""
    starts = text.count("Test run started.")
    totals = re.findall(r"\bTest run with (\d+) tests? (?:in \d+ suites? )?passed\b", text)
    skipped = len(re.findall(r"(?m)^.*?➜ Test [^\n]+ skipped\b", text))
    return (sum(map(int, totals)) if starts and len(totals) == starts else None, skipped)


def uses_xcode_ios_runner() -> bool:
    return platform.system() == "Darwin"


@lru_cache(maxsize=1)
def ios_destination() -> str:
    permitted_id = os.environ.get("RUNO_IOS_SIMULATOR_UDID", "")
    if not re.fullmatch(r"[A-F0-9]{8}(?:-[A-F0-9]{4}){3}-[A-F0-9]{12}", permitted_id):
        raise ValueError("Set RUNO_IOS_SIMULATOR_UDID to the approved local simulator UDID.")
    permitted_runtime = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
    explicit = os.environ.get("NATIVEAI_IOS_DESTINATION")
    if explicit:
        parts = dict(part.split("=", 1) for part in explicit.split(",") if "=" in part)
        if parts.get("platform") != "iOS Simulator" or parts.get("id") != permitted_id:
            raise ValueError("Only the existing iOS 26.5 iPhone 17 Pro Max is permitted.")

    result = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "-j"],
        check=True,
        capture_output=True,
        text=True,
        timeout=30,
    )
    devices = json.loads(result.stdout).get("devices", {})
    if not any(device.get("udid") == permitted_id
               and device.get("deviceTypeIdentifier") == "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max"
               and device.get("isAvailable") is True
               for device in devices.get(permitted_runtime, [])):
        raise RuntimeError("The permitted iOS 26.5 Simulator is unavailable; no device was created.")
    return f"platform=iOS Simulator,id={permitted_id}"


def swift_package_command(
    package: Path, action: str, scratch: Path | None = None, target: str | None = None
) -> list[str]:
    command = ["swift", action, "--package-path", str(package), "-j", "4",
               "-Xswiftc", "-warnings-as-errors"]
    if scratch is not None:
        command += ["--scratch-path", str(scratch)]
    if platform.system() == "Darwin":
        command += ["--triple", f"{platform.machine()}-apple-macosx26.0"]
    if target is not None:
        command += ["--target", target]
    return command


@lru_cache(maxsize=None)
def package_scheme(package: Path, target: str | None = None) -> str:
    command = ["xcodebuild", "-list", "-json"]
    with tempfile.TemporaryFile(mode="w+") as output, tempfile.TemporaryFile(mode="w+") as errors:
        code = run_package_command(command, package, output, timeout=60, stderr=errors)
        output.seek(0)
        errors.seek(0)
        stdout, stderr = output.read(), errors.read()
    if code:
        raise subprocess.CalledProcessError(code, command, output=stdout, stderr=stderr)
    workspace = json.loads(stdout)["workspace"]
    schemes = workspace["schemes"]
    if target is not None:
        if target not in schemes:
            raise ValueError(f"Package {package} has no scheme for target {target}.")
        return target
    name = workspace["name"]
    # A product scheme can omit sibling test targets. Prefer the complete package.
    for candidate in (f"{name}-Package", name):
        if candidate in schemes:
            return candidate
    raise ValueError(f"No package test scheme found for {package}: {schemes}")


def xcodebuild_command(
    package: Path, action: str, derived_data: Path, target: str | None = None
) -> list[str]:
    if action not in {"build", "test"}:
        raise ValueError(f"Unsupported Xcode package action: {action}")
    return [
        "xcodebuild",
        "-scheme",
        package_scheme(package, target),
        "-destination",
        ios_destination(),
        "-derivedDataPath",
        str(derived_data),
        "-parallelizeTargets",
        "-jobs",
        "4",
        "-parallel-testing-enabled",
        "NO",
        action,
        "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES",
        "SWIFT_SUPPRESS_WARNINGS=NO",
    ]


def run_package_command(
    command, package, log, *, timeout, environment=None, stderr=subprocess.STDOUT
) -> int:
    """Run in the owning package and join the compiler group on interruption."""
    with subprocess.Popen(
        command, cwd=package, env=environment, stdout=log,
        stderr=stderr, start_new_session=True,
    ) as process:
        try:
            return process.wait(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            try:
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    pass
            finally:
                # The parent can exit while a compiler child ignores SIGTERM.
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.wait(timeout=10)
            log.write("\nInterrupted/timed out: owned compiler group was terminated.\n")
            return 124
