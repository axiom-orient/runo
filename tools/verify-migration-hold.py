#!/usr/bin/env python3
"""Compile/test exact portable source files. This is NOT an Apple SDK build."""
from pathlib import Path
import hashlib
import json
import shutil
import subprocess
import tempfile

from apple_package_runner import uses_xcode_ios_runner, xcodebuild_command

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'docs/verification/current'
OUT.mkdir(parents=True, exist_ok=True)
APPLE = ROOT / 'MigrationHold/Aco'
PACKAGES = ROOT / 'Model'
PROVIDER = ROOT / 'MigrationHold/Aco/Packages/RunoProviderAco'
files = []

def copy(source: Path, destination: Path):
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, destination)
    files.append({'source': str(source.relative_to(ROOT)), 'sha256': hashlib.sha256(source.read_bytes()).hexdigest()})

with tempfile.TemporaryDirectory(prefix='native-boundary-qualification-') as directory:
    work = Path(directory)
    for source in (APPLE / 'Sources/AcoCore').glob('*.swift'):
        copy(source, work / 'Sources/AcoCore' / source.name)
    copy(APPLE / 'Sources/Aco/OperationController.swift', work / 'Sources/Aco/OperationController.swift')
    copy(PROVIDER / 'Sources/RunoProviderAco/AcoTextClient.swift', work / 'Sources/RunoProviderAco/AcoTextClient.swift')
    copy(PROVIDER / 'Sources/RunoProviderAco/NativeRuntimeBinding.swift', work / 'Sources/RunoProviderAco/NativeRuntimeBinding.swift')
    for source in (APPLE / 'Tests/AcoCoreTests').glob('*.swift'):
        copy(source, work / 'Tests/AcoCoreTests' / source.name)
    copy(APPLE / 'Tests/AcoTests/OperationControllerTests.swift', work / 'Tests/AcoTests/OperationControllerTests.swift')
    for source in (PROVIDER / 'Tests/RunoProviderAcoTests').glob('*.swift'):
        copy(source, work / 'Tests/RunoProviderAcoTests' / source.name)
    manifest = '''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "PortableBoundaryQualification", platforms: [.iOS(.v17)], dependencies: [
.package(name: "LanguageModelCore", path: CORE),
.package(name: "LanguageModelRuntime", path: RUNTIME)
], targets: [
.target(name: "AcoCore"),
.target(name: "Aco", dependencies: ["AcoCore"]),
.target(name: "RunoProviderAco", dependencies: [.product(name: "LanguageModelCore", package: "LanguageModelCore"), .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime")]),
.testTarget(name: "AcoCoreTests", dependencies: ["AcoCore"]),
.testTarget(name: "AcoTests", dependencies: ["Aco"]),
.testTarget(name: "RunoProviderAcoTests", dependencies: ["RunoProviderAco", .product(name: "LanguageModelCore", package: "LanguageModelCore"), .product(name: "LanguageModelRuntime", package: "LanguageModelRuntime")])
], swiftLanguageModes: [.v6])
'''.replace('path: CORE', 'path: ' + json.dumps(str(PACKAGES / 'LanguageModelCore'))).replace('path: RUNTIME', 'path: ' + json.dumps(str(PACKAGES / 'LanguageModelRuntime')))
    (work / 'Package.swift').write_text(manifest)
    if uses_xcode_ios_runner():
        command = xcodebuild_command(work, 'test', work/'.derived-data')
    else:
        command = ['swift', 'test', '--package-path', str(work), '-j', '4', '-Xswiftc', '-warnings-as-errors']
    with (OUT / 'migration-hold.log').open('w') as log:
        completed = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT)
    report = {
        'check': 'exact-source migration-hold regression ONLY; not an active product',
        'status': 'PASS' if completed.returncode == 0 else 'FAIL',
        'exitCode': completed.returncode,
        'command': command,
        'scope': files,
        'excluded': ['AcoSession.swift, native FoundationModels factory, NativeRuntimeLanguageModel.swift', 'Apple SDK build/link', 'vendor dependency resolution', 'native model inference', 'physical device', 'NativeRuntimeLanguageModelTests: 5 tests guarded by canImport(FoundationModels)'],
        'note': 'On macOS the test runs on the discovered iOS Simulator. Effect closures in provider tests are deterministic test fixtures, not evidence of production model availability or inference.'
    }
    (OUT / 'migration-hold.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps({'status': report['status'], 'exitCode': completed.returncode, 'log': str(OUT / 'migration-hold.log')}))
    raise SystemExit(completed.returncode)
