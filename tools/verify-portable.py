#!/usr/bin/env python3
"""Run the real local SwiftPM contracts and Agent kernel target. No model inference proof."""
from pathlib import Path
import argparse
import hashlib
import json
import os
import platform
import re
import subprocess
import tempfile

from apple_package_runner import run_package_command, swift_package_command, uses_xcode_ios_runner, xcodebuild_command

ROOT = Path(__file__).resolve().parents[1]
OUT = Path(os.environ.get('NATIVEAI_VERIFICATION_OUTPUT', ROOT / 'docs/verification/current')).resolve()
TIMEOUT_SECONDS = 600 if uses_xcode_ios_runner() else 240
CASES = [
    ('model-core', 'test', 'Model/LanguageModelCore', None, 'Core value contracts; no provider I/O'),
    ('model-runtime', 'test', 'Model/LanguageModelRuntime', None, 'Runtime/session/executor contracts with controlled provider fixtures'),
    ('remote-text', 'test', 'Providers/RemoteText', None, 'Google Interactions and Claude Messages contracts with local fixtures; no authentication or network'),
    ('native-language-models', 'test', 'Model/NativeLanguageModels', None, 'Facade projection, not live inference'),
    ('model-hub', 'test', 'Model/ModelHub', None, 'Hub contract tests, not a live download'),
    ('apple-system-contract', 'test', 'Providers/AppleSystemModel', None, 'Common adapter tests; Apple-only tests are conditional and not qualified on Linux'),
    ('native-root-build', 'build', 'Agent/RunoPackage', 'Runo', 'Actual manifest kernel target; NOT the Manager or full package'),
    ('chatgpt-account', 'test', 'Providers/ChatGPT/Account', None, 'Actual account lifecycle; injected credential/authorization ports, no native login proof'),
    ('chatgpt-text', 'test', 'Providers/ChatGPT/Text', None, 'Actual Text + Account composition; controlled transport, no live subscription proof'),
    ('chatgpt-image', 'test', 'Providers/ChatGPT/Image', None, 'Actual Image + Account composition; completion ownership, not pixel/provider quality'),
    ('chatgpt-text-provider', 'test', 'Providers/ChatGPT/TextProvider', None, 'Actual standalone provider binding/admission tests; no live inference'),
]

def hashes(package):
    roots = {package, ROOT / 'Model/LanguageModelCore', ROOT / 'Model/LanguageModelRuntime'}
    if package.is_relative_to(ROOT / 'Providers/ChatGPT'):
        roots.update(ROOT / 'Providers/ChatGPT' / name for name in ('Account', 'Text', 'Image'))
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
            for root in roots for p in sorted(root.rglob('*'))
            if p.is_file() and p.suffix in ('.swift', '.h', '.modulemap')
            and not set(p.parts) & {'.build', '.swiftpm', '.git'}
            and (p.name == 'Package.swift' or 'Sources' in p.parts or 'Tests' in p.parts)}

def swift_testing_count(text):
    """Count each Swift Testing process once. Ignore nested suites and XCTest summaries."""
    starts = text.count('Test run started.')
    totals = re.findall(r'\bTest run with (\d+) tests? (?:in \d+ suites? )?passed\b', text)
    return sum(map(int, totals)) if starts and len(totals) == starts else None


def run(scratch, host=False):
    if scratch == ROOT or scratch.is_relative_to(ROOT):
        raise SystemExit('Scratch must be outside the source workspace.')
    scratch.mkdir(parents=True, exist_ok=True)
    OUT.mkdir(parents=True, exist_ok=True)
    results = []
    for name, verb, relative, target, scope in CASES:
        package = ROOT / relative
        if uses_xcode_ios_runner() and not host:
            command = xcodebuild_command(package, verb, scratch / name, target)
        else:
            command = swift_package_command(package, verb, scratch / name, target)
        source_hashes = hashes(ROOT / relative)
        with (OUT / (name + '.log')).open('w') as log:
            code = run_package_command(command, package, log, timeout=TIMEOUT_SECONDS)
        text = (OUT / (name + '.log')).read_text()
        tests = swift_testing_count(text)
        skipped = len(re.findall(r'(?m)^➜ Test [^\n]+ skipped\b', text))
        passed = code == 0 and (verb == 'build' or (tests is not None and tests > skipped))
        entry = {'name': name, 'status': 'PASS' if passed else 'FAIL', 'exitCode': code,
                 'command': command, 'cwd': str(package), 'scope': scope, 'swiftTestingCount': tests,
                 'swiftTestingSkipped': skipped, 'sourceHashes': source_hashes}
        results.append(entry)
        print(name, entry['status'], entry['swiftTestingCount'], flush=True)
    result = {'status': 'PASS' if all(r['status'] == 'PASS' for r in results) else 'FAIL',
              'platform': platform.platform(),
              'swift': subprocess.run(['swift', '--version'], capture_output=True, text=True, check=True).stdout.strip(),
              'results': results,
              'limits': ['No native SDK/Metal/device/account or actual model inference proof.',
                         'ASK and artifact-store platform gates are separate; this is not a full workspace build.',
                         'A conditional branch excluded by the compiler is not a passing native test.',
                         'Host checks and iOS Simulator checks qualify only the selected platform.'],
              'runner': 'ios-simulator' if uses_xcode_ios_runner() and not host else 'host-contracts'}
    (OUT / 'portable.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
    return 0 if result['status'] == 'PASS' else 1

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--host', action='store_true', help='Run host contracts without an iOS Simulator; not an iOS runtime gate.')
    parser.add_argument('--scratch', type=Path, help='Optional persistent build cache outside this workspace')
    args = parser.parse_args()
    if args.scratch:
        raise SystemExit(run(args.scratch.resolve(), args.host))
    with tempfile.TemporaryDirectory(prefix='nativeai-portable-') as directory:
        raise SystemExit(run(Path(directory), args.host))
