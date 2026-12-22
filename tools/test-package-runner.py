#!/usr/bin/env python3
"""Runner regressions. Native compilation is verified by the package scripts."""
import json
import runpy
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from native_gate import assess_suite, verdict
from apple_package_runner import swift_testing_counts, ios_destination, package_scheme, run_package_command, swift_package_command, xcodebuild_command


class TestEvidenceTests(unittest.TestCase):
    def test_native_gate_requires_the_exact_cases_and_a_successful_exit(self):
        suite = runpy.run_path(str(Path(__file__).with_name("verify-macos-native.py")))["suite"]
        log = ("◇ Test run started.\n✔ Test alpha() passed after 0.1 seconds.\n"
               "✔ Test beta() passed after 0.1 seconds.\n✔ Test run with 2 tests passed after 0.2 seconds.")
        def check(code, text):
            with patch.dict(suite.__globals__, run=lambda *_: ({"exit": code}, text)):
                return suite("agent", "demo", ["alpha", "beta"], Path("."), Path("."))["ok"]
        self.assertTrue(check(0, log))
        self.assertFalse(check(1, log))
        self.assertFalse(check(0, log.replace("beta()", "other()")))
        self.assertFalse(check(0, log.replace("beta()", "alpha()")))
        self.assertFalse(check(0, log + "\n➜ Test extra() skipped."))
        self.assertFalse(check(0, "warning: No matching test cases were run"))

    def test_account_definitions_must_be_present_and_unique(self):
        source = '@Test("one") func a() {} @Test("one") func b() {}'
        log = ('◇ Test run started.\n✔ Test "one" passed after 0.1 seconds.\n'
               '✔ Test run with 1 test passed after 0.1 seconds.')
        self.assertTrue(assess_suite({"exit": 0}, log, ["a"], source)["ok"])
        result = assess_suite({"exit": 0}, log, ["a", "missing"], source)
        self.assertEqual(result["undefined"], ["missing"])
        self.assertFalse(result["ok"])
        self.assertFalse(assess_suite({"exit": 0}, log, ["a", "b"], source)["ok"])

    def test_host_and_product_evidence_are_independent(self):
        good, bad = {"ok": True}, {"ok": False}
        not_launched = {"ok": False, "launched": False}
        self.assertEqual(verdict(None, bad, True), "SUITE_FAILED")
        self.assertEqual(verdict(None, good, True), "PASS")
        self.assertEqual(verdict(None, good, False), "SOURCE_CHANGED")
        self.assertEqual(verdict(good, good, False), "SOURCE_CHANGED")
        self.assertEqual(verdict(not_launched, good, False), "SOURCE_CHANGED")
        self.assertEqual(verdict(not_launched, good, True), "SUITE_FAILED")
        self.assertEqual(verdict({"ok": True, "launched": False}, good, True), "SUITE_FAILED")
        self.assertEqual(verdict({"ok": False, "launched": True, "exit": 124}, good, True),
                         "BLOCKED_HOST")
        self.assertEqual(verdict(bad, good, True), "BLOCKED_HOST")
        self.assertEqual(verdict(good, bad, True), "SUITE_FAILED")
        self.assertEqual(verdict(good, good, True), "PASS")

    def test_portable_execution_count_excludes_skips(self):
        counts = runpy.run_path(str(Path(__file__).with_name("verify-portable.py")))["test_counts"]
        log = "◇ Test run started.\n➜ Test live() skipped.\n✔ Test run with 11 tests passed."
        self.assertEqual(counts(log)["swiftTestingExecuted"], 10)
        self.assertEqual(counts(log.replace("11 tests", "1 test"))["swiftTestingExecuted"], 0)
        self.assertIsNone(counts(log + "\n◇ Test run started.")["swiftTestingExecuted"])

    def test_empty_partial_and_skipped_are_not_execution_evidence(self):
        for log in ("", "Build complete!", "Test run started.", "Test run with 2 tests passed.",
                    "Test run started.\nTest run with 0 tests passed.",
                    "Test run started.\n➜ Test live() skipped.\nTest run with 1 test passed."):
            count, skipped = swift_testing_counts(log)
            self.assertFalse(count is not None and count > skipped)

    def test_multiple_suites_are_not_double_counted(self):
        log = ("Test run started.\n➜ Test live() skipped.\nTest run with 2 tests in 1 suite passed.\n"
               "Test run started.\nTest run with 3 tests in 0 suites passed.")
        self.assertEqual(swift_testing_counts(log), (5, 1))
        self.assertEqual(swift_testing_counts(log + "\nTest run started."), (None, 1))


class PackageSchemeTests(unittest.TestCase):
    def tearDown(self):
        package_scheme.cache_clear()

    def discovery(self, schemes):
        def run(command, package, log, **kwargs):
            log.write(json.dumps({"workspace": {"name": "Example", "schemes": schemes}}))
            return 0
        return run

    def test_complete_package_includes_sibling_products(self):
        with patch("apple_package_runner.run_package_command", side_effect=self.discovery([
            "Example", "Example-Package", "Sibling"
        ])) as discover:
            self.assertEqual(package_scheme(Path("/source/Example")), "Example-Package")
            self.assertEqual(discover.call_args.args[1], Path("/source/Example"))

    def test_single_product_and_explicit_build_target(self):
        with patch("apple_package_runner.run_package_command", side_effect=self.discovery([
            "Example", "Sibling"
        ])):
            self.assertEqual(package_scheme(Path("/source/Example")), "Example")
            with patch("apple_package_runner.ios_destination", return_value="platform=iOS Simulator,id=test"):
                command = xcodebuild_command(Path("/source/Example"), "build", Path("/scratch"), "Sibling")
            self.assertEqual(command[command.index("-scheme") + 1], "Sibling")

    def test_missing_target_never_falls_back_to_other_product(self):
        with patch("apple_package_runner.run_package_command", side_effect=self.discovery(["Example"])):
            with self.assertRaises(ValueError):
                package_scheme(Path("/source/Example"), "Missing")

    def test_unknown_package_scheme_is_not_guessed(self):
        with patch("apple_package_runner.run_package_command", side_effect=self.discovery(["Dependency"])):
            with self.assertRaises(ValueError):
                package_scheme(Path("/source/Example"))

    def test_failed_discovery_preserves_exit_and_cannot_select_a_scheme(self):
        with patch("apple_package_runner.run_package_command", return_value=124) as discover:
            with self.assertRaises(subprocess.CalledProcessError) as failure:
                package_scheme(Path("/source/Example"))
            self.assertEqual(failure.exception.returncode, 124)
            self.assertEqual(discover.call_args.kwargs["timeout"], 60)


class SimulatorSelectionTests(unittest.TestCase):
    approved = {"RUNO_IOS_SIMULATOR_UDID": "11111111-1111-4111-8111-111111111111"}

    def test_local_approval_required_before_discovery(self):
        with patch.dict(os.environ, {}, clear=True), patch("apple_package_runner.subprocess.run") as run:
            with self.assertRaises(ValueError):
                ios_destination()
            run.assert_not_called()

    def tearDown(self):
        ios_destination.cache_clear()

    def test_only_existing_approved_devices_can_be_selected(self):
        payload = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
            {"udid": "unapproved", "name": "iPhone 15", "state": "Booted", "isAvailable": True},
            {"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max", "udid": "11111111-1111-4111-8111-111111111111", "name": "iPhone 17 Pro Max", "state": "Shutdown", "isAvailable": True},
        ]}}
        with patch.dict(os.environ, self.approved, clear=True), patch("apple_package_runner.subprocess.run") as run:
            run.return_value.stdout = json.dumps(payload)
            self.assertEqual(ios_destination(), "platform=iOS Simulator,id=11111111-1111-4111-8111-111111111111")
            self.assertEqual(run.call_args.args[0], ["xcrun", "simctl", "list", "devices", "available", "-j"])

    def test_unapproved_override_is_rejected_without_dispatch(self):
        with patch.dict(os.environ, {**self.approved, "NATIVEAI_IOS_DESTINATION": "platform=iOS Simulator,id=unapproved"}, clear=True), patch("apple_package_runner.subprocess.run") as run:
            with self.assertRaises(ValueError):
                ios_destination()
            run.assert_not_called()

    def test_missing_approved_devices_never_creates_a_device(self):
        with patch.dict(os.environ, self.approved, clear=True), patch("apple_package_runner.subprocess.run") as run:
            run.return_value.stdout = json.dumps({"devices": {}})
            with self.assertRaises(RuntimeError):
                ios_destination()
            self.assertEqual(run.call_count, 1)

    def test_booted_ios27_never_replaces_the_permitted_device(self):
        payload = {"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
                {"udid": "22222222-2222-4222-8222-222222222222", "state": "Booted", "isAvailable": True},
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
                {"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max", "udid": "11111111-1111-4111-8111-111111111111", "state": "Shutdown", "isAvailable": True},
            ],
        }}
        with patch.dict(os.environ, self.approved, clear=True), patch("apple_package_runner.subprocess.run") as run:
            run.return_value.stdout = json.dumps(payload)
            self.assertEqual(ios_destination(), "platform=iOS Simulator,id=11111111-1111-4111-8111-111111111111")

    def test_ios27_override_is_rejected_without_dispatch(self):
        with patch.dict(os.environ, {**self.approved, "NATIVEAI_IOS_DESTINATION": "platform=iOS Simulator,id=22222222-2222-4222-8222-222222222222"}, clear=True), patch("apple_package_runner.subprocess.run") as run:
            with self.assertRaises(ValueError):
                ios_destination()
            run.assert_not_called()

    def test_explicit_destination_must_exist_in_the_correct_runtime(self):
        destination = "platform=iOS Simulator,id=11111111-1111-4111-8111-111111111111"
        for payload in ({"devices": {}}, {"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
                {"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max", "udid": "11111111-1111-4111-8111-111111111111", "isAvailable": True},
            ],
        }}, {"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-26-5": [
                {"deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max", "udid": "11111111-1111-4111-8111-111111111111", "isAvailable": False},
            ],
        }}):
            with self.subTest(payload=payload), patch.dict(os.environ, {**self.approved, "NATIVEAI_IOS_DESTINATION": destination}, clear=True), patch("apple_package_runner.subprocess.run") as run:
                ios_destination.cache_clear()
                run.return_value.stdout = json.dumps(payload)
                with self.assertRaises(RuntimeError):
                    ios_destination()
                self.assertEqual(run.call_count, 1)


class HostCommandTests(unittest.TestCase):
    def test_host_contracts_set_both_compiler_and_linker_deployment_without_simulator_discovery(self):
        with patch("apple_package_runner.platform.system", return_value="Darwin"), patch("apple_package_runner.platform.machine", return_value="arm64"), patch("apple_package_runner.subprocess.run") as run:
            command = swift_package_command(Path("/source/Example"), "test", Path("/scratch"))
            self.assertEqual(command[command.index("--triple") + 1], "arm64-apple-macosx26.0")
            self.assertEqual(command[command.index("--scratch-path") + 1], "/scratch")
            run.assert_not_called()

    def test_non_apple_host_keeps_its_native_target(self):
        with patch("apple_package_runner.platform.system", return_value="Linux"):
            command = swift_package_command(Path("/source/Example"), "build", target="Example")
            self.assertNotIn("--triple", command)
            self.assertEqual(command[command.index("--target") + 1], "Example")


class PackageExecutionTests(unittest.TestCase):
    def test_package_directory_environment_and_nonzero_exit_are_preserved(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            with (root / "run.log").open("w") as log:
                code = run_package_command([
                    sys.executable, "-c",
                    "import os; print(os.getcwd()); print(os.environ['RUNNER_TEST_VALUE']); raise SystemExit(7)",
                ], root, log, timeout=10, environment={**os.environ, "RUNNER_TEST_VALUE": "fixture"})
            self.assertEqual(code, 7)
            self.assertEqual((root / "run.log").read_text().splitlines(), [str(root), "fixture"])

    @unittest.skipUnless(hasattr(os, "killpg"), "POSIX process groups required")
    def test_timeout_terminates_child_even_when_parent_exits_first(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            import fcntl
            child = ("import fcntl,os,signal,time; from pathlib import Path; "
                     "lease=open('child.lock','w'); fcntl.flock(lease,fcntl.LOCK_EX); "
                     "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                     "Path('child.pid').write_text(str(os.getpid())); time.sleep(60)")
            parent = ("import subprocess,sys,time; "
                      f"subprocess.Popen([sys.executable, '-c', {child!r}]); time.sleep(60)")
            pid = None
            try:
                with (root / "run.log").open("w") as log:
                    code = run_package_command([sys.executable, "-c", parent], root, log, timeout=1)
                self.assertEqual(code, 124)
                pid = int((root / "child.pid").read_text())
                deadline = time.monotonic() + 3
                # The child holds this lock from before publishing its PID until
                # process exit. Observing release needs no process-list permissions.
                with (root / "child.lock").open("r+") as lease:
                    while time.monotonic() < deadline:
                        try:
                            fcntl.flock(lease, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        except BlockingIOError:
                            time.sleep(0.01)
                        else:
                            pid = None
                            break
                    else:
                        self.fail("Compiler child survived timeout supervision")
            finally:
                if pid is not None:
                    try:
                        os.kill(pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass


if __name__ == "__main__":
    unittest.main()
