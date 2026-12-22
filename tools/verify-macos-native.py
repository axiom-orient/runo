#!/usr/bin/env python3
"""Recheck the original macOS WebKit and loopback failures without signing in."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import socket
import subprocess
import sys
import tempfile

from apple_package_runner import run_package_command
from native_gate import CALLBACK, INTERRUPTIONS, WEB, assess_suite, verdict

ROOT = Path(__file__).resolve().parents[1]
CONTROL = ROOT / "tools/macos-webkit-control.swift"


def source_digest(package):
    root = ROOT / package
    files = [root / "Package.swift"]
    for folder in ("Sources", "Tests"):
        files.extend(p for p in (root / folder).rglob("*") if p.is_file() and not p.name.startswith("."))
    digest = hashlib.sha256()
    for path in sorted(files):
        digest.update(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(ROOT)}\n".encode())
    return digest.hexdigest()


def loopback():
    try:
        with socket.socket() as listener:
            listener.settimeout(3)
            listener.bind(("127.0.0.1", 0))
            listener.listen(1)
            with socket.create_connection(listener.getsockname(), timeout=3) as client:
                connection, _ = listener.accept()
                with connection:
                    connection.settimeout(3)
                    client.sendall(b"x")
                    return {"ok": connection.recv(1) == b"x"}
    except OSError as error:
        return {"ok": False, "errno": error.errno, "error": str(error)}


def run(name, command, output, timeout=600, *, record_launch=False):
    log = output / (name + ".log")
    launched = True
    with log.open("w") as stream:
        try:
            status = run_package_command(command, ROOT, stream, timeout=timeout)
        except subprocess.TimeoutExpired:
            status = 124
        except OSError as error:
            launched = False
            print(error, file=stream)
            status = 127
    result = {"command": command, "exit": status}
    if record_launch:
        result["launched"] = launched
    return result, log.read_text(errors="replace")


def suite(name, package, cases, scratch, output):
    build_dir = "agent" if name == "interruptions" else name
    command = ["swift", "test", "--package-path", str(ROOT / package),
               "--scratch-path", str(scratch / build_dir), "--jobs", "4",
               "--filter", "|".join(cases)]
    titles = None
    if name == "account":
        source = ROOT / package / "Tests/ChatGPTAccountTests/LocalhostCallbackServerTests.swift"
        titles = source.read_text() if source.is_file() else ""
    result, log = run(name, command, output)
    return assess_suite(result, log, cases, titles)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="New directory for logs and results")
    parser.add_argument("--scratch", type=Path, help="Reusable SwiftPM build directory")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("Requires macOS and Xcode.")
    output = args.output or Path(tempfile.mkdtemp(prefix="runo-native-"))
    if args.output:
        output.mkdir(parents=True, exist_ok=False)
    print("Evidence", output.resolve(), flush=True)
    report = {"loopback": loopback(), "controlSHA256": hashlib.sha256(CONTROL.read_bytes()).hexdigest()}
    report["host"] = {"macOS": platform.mac_ver()[0], "arch": platform.machine()}
    for key, command in (("swift", ["swift", "--version"]), ("xcode", ["xcodebuild", "-version"])):
        check, text = run(key, command, output, timeout=30)
        report["host"][key] = dict(check, version=text.strip())
    packages = ["Agent/RunoPackage", "Model/LanguageModelCore", "Model/LanguageModelRuntime",
                "Providers/ChatGPT/Account"]
    report["sourceSHA256"] = {p: source_digest(p) for p in packages}
    with tempfile.TemporaryDirectory(prefix="runo-build-") as work:
        binary = Path(work) / "Control"
        scratch = args.scratch or Path(work)
        build, _ = run("compile", ["xcrun", "swiftc", "-parse-as-library", str(CONTROL),
                                   "-o", str(binary)], output)
        report["compile"] = build
        web = {"ok": False, "launched": False}
        if not build["exit"]:
            web, log = run("control", [str(binary)], output, timeout=25, record_launch=True)
            web["ok"] = web["launched"] and web["exit"] == 0 and "WEBKIT_OK" in log.splitlines()
        report["webkit"] = web
        report["account"] = suite("account", "Providers/ChatGPT/Account", CALLBACK, scratch, output)
        report["interruptions"] = suite("interruptions", "Agent/RunoPackage", INTERRUPTIONS, scratch, output)
        report["agent"] = suite("agent", "Agent/RunoPackage", WEB, scratch, output)
    report["unchanged"] = (
        report["controlSHA256"] == hashlib.sha256(CONTROL.read_bytes()).hexdigest()
        and all(source_digest(p) == digest for p, digest in report["sourceSHA256"].items())
    )
    report["gates"] = {
        name: verdict(report[control], report[name], report["unchanged"])
        for control, name in (("loopback", "account"), ("webkit", "agent"))
    }
    report["gates"]["interruptions"] = verdict(None, report["interruptions"], report["unchanged"])
    success = all(value == "PASS" for value in report["gates"].values())
    print(report["gates"])
    report["status"] = "PASS" if success else "BLOCKED"
    (output / "results.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    for key in ("loopback", "webkit", "account", "agent", "interruptions"):
        result = report[key]
        if not result.get("launched", True):
            print(key, "NOT_RUN")
        else:
            print(key, "PASS" if result["ok"] else "FAIL")
    return 0 if success else 1


if __name__ == "__main__":
    sys.exit(main())
