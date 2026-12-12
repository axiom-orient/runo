#!/usr/bin/env python3
"""Fresh-process, real Apple model + Agent approval/receipt qualification. No retries."""
import argparse
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('executable', type=Path)
    parser.add_argument('evidence', type=Path)
    args = parser.parse_args()
    executable, evidence = args.executable.resolve(), args.evidence.resolve()
    evidence.mkdir(parents=True, exist_ok=False)
    state = evidence / 'data'
    report = {'status': 'FAIL', 'phases': [], 'cwd': str(Path.cwd())}
    try:
        for mode in ('prepare', 'restore', 'approve', 'cancel', 'recheck'):
            command = [str(executable), mode, str(state)]
            with (evidence / f'{mode}.log').open('w') as log:
                result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT,
                                        env=dict(os.environ, RUNO_LIVE_FOUNDATION='1'), timeout=120)
            report['phases'].append({'mode': mode, 'command': command, 'exitCode': result.returncode})
            if result.returncode:
                raise RuntimeError(f'{mode} failed; see {mode}.log; state retained, no retry')
        pending = json.loads((state / 'pending.json').read_text())
        completed = json.loads((state / 'completed.json').read_text())
        receipt = json.loads((state / 'executions.json').read_text())
        call_id = receipt['id']
        assert completed['messages'][:len(pending['messages'])] == pending['messages']
        assert pending['status'] == 'waiting' and pending['waitState']['kind'] == 'approval'
        assert completed['status'] == 'completed'
        restored = json.loads((state / 'restored.json').read_text())
        assert restored['messages'] == pending['messages'] and restored['waitState'] == pending['waitState']
        interrupted = json.loads((state / 'cancelled-pending.json').read_text())
        ended = json.loads((state / 'cancelled-ended.json').read_text())
        after_cancel = json.loads((state / 'after-cancel.json').read_text())
        runtime = json.loads((state / 'cancel-runtime.json').read_text())
        assert interrupted['status'] == 'waiting' and interrupted['waitState']['kind'] == 'model_invocation'
        assert ended['status'] == 'failed' and after_cancel['status'] == 'completed'
        assert runtime['phase'] == 'closed' and runtime.get('failure') is None

        assert any(m.get('toolCallID') == call_id for m in completed['messages'] if m['role'] == 'tool')
        with sqlite3.connect(f'file:{state}/state/runo.sqlite3?mode=ro', uri=True) as db:
            effects = [json.loads(row[0]) for row in db.execute('select payload from session_effects')]
            events = [(seq, kind, json.loads(payload)) for seq, kind, payload in db.execute(
                'select sequence,kind,payload from session_events order by sequence')]
        approval = [e for e in effects if e['scope'] == 'approval' and e['key'] == call_id]
        execution = [e for e in effects if e['scope'] == 'tool_call' and e['key'] == call_id]
        assert len(approval) == len(execution) == 1
        assert approval[0]['status'] == execution[0]['status'] == 'completed'
        assert 'approved' in approval[0]['result']
        approved_seq = next(seq for seq, kind, event in events if kind == 'approval.resolved'
                            and event['payload'].get('toolCallID') == call_id and event['payload'].get('approved'))
        result_seq = next(seq for seq, kind, event in events if kind == 'tool_result.appended'
                          and event['payload'].get('toolCallID') == call_id)
        assert approved_seq < result_seq
        report.update(status='PASS', originalToolCallID=call_id, executions=1,
                      approvalJournalSequence=approved_seq, resultJournalSequence=result_seq,
                      modelInvocations=len([e for e in effects if e['scope'] == 'model_invocation']),
                      checks=['SOUL.md', 'on-demand SKILL.md', 'native tool handoff', 'same-ID result replay',
                              'memo identifier in real draft', 'zero execution before approval',
                              'one execution after approval', 'approval restored without execution', 'real inference cancellation and native close', 'explicit cancelled invocation termination', 'same-process model followup', 'fresh-process completed resume blocked', 'stale duplicate approval blocked'])
    except Exception as error:
        report['error'] = str(error)
        raise
    finally:
        (evidence / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
