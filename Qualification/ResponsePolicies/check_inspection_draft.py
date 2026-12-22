#!/usr/bin/env python3
"""Fresh-process, real Apple model + Agent approval/receipt qualification. No retries."""
import argparse
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
import subprocess


def require(condition, detail):
    if not condition:
        raise ValueError(detail)


def read_session_journal(store_root, session_id, call_id):
    # StoreLayout.databaseURL for this harness's explicit AgentDataStore.directory(root/state).
    database = (store_root / 'native-agent.sqlite3').as_uri() + '?mode=ro'
    with closing(sqlite3.connect(database, uri=True)) as db:
        db.execute('BEGIN')
        scope = (session_id,)
        effects = [json.loads(payload) for (payload,) in db.execute(
            'SELECT payload FROM session_effects WHERE session_id = ?', scope)]
        events = [(seq, kind, json.loads(payload)) for seq, kind, payload in db.execute(
            'SELECT sequence, kind, payload FROM session_events WHERE session_id = ? ORDER BY sequence', scope)]
    approval = [e for e in effects if e['scope'] == 'approval' and e['key'] == call_id]
    execution = [e for e in effects if e['scope'] == 'tool_call' and e['key'] == call_id]
    require(len(approval) == len(execution) == 1, 'expected one approval and one tool receipt')
    require(approval[0]['status'] == execution[0]['status'] == 'completed', 'receipt not complete')
    require('approved' in approval[0]['result'], 'original tool not approved')
    approved = [seq for seq, kind, event in events if kind == 'approval.resolved'
                and event['payload'].get('toolCallID') == call_id and event['payload'].get('approved')]
    appended = [seq for seq, kind, event in events if kind == 'tool_result.appended'
                and event['payload'].get('toolCallID') == call_id]
    require(len(approved) == len(appended) == 1, 'expected one approval and one result event')
    require(approved[0] < appended[0], 'tool result precedes approval')
    return dict(executions=len(execution), approvalJournalSequence=approved[0],
                resultJournalSequence=appended[0],
                modelInvocations=sum(e['scope'] == 'model_invocation' for e in effects))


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
        require(pending['messages'] and completed['messages'][:len(pending['messages'])] == pending['messages'],
                'approved transcript lost the pending prefix')
        require(pending['status'] == 'waiting' and pending['waitState']['kind'] == 'approval', 'expected approval wait')
        require(completed['status'] == 'completed', 'session did not complete')
        restored = json.loads((state / 'restored.json').read_text())
        require(restored['messages'] == pending['messages'] and restored['waitState'] == pending['waitState'],
                'restored approval differs')
        interrupted = json.loads((state / 'cancelled-pending.json').read_text())
        ended = json.loads((state / 'cancelled-ended.json').read_text())
        after_cancel = json.loads((state / 'after-cancel.json').read_text())
        runtime = json.loads((state / 'cancel-runtime.json').read_text())
        require(interrupted['status'] == 'waiting' and interrupted['waitState']['kind'] == 'model_invocation',
                'missing interrupted invocation')
        require(ended['status'] == 'failed' and after_cancel['status'] == 'completed', 'invalid cancellation result')
        require(runtime['phase'] == 'closed' and runtime.get('failure') is None, 'runtime did not close')

        require(sum(m.get('toolCallID') == call_id for m in completed['messages'] if m['role'] == 'tool') == 1,
                'expected one result for the original call')
        session_id = pending['sessionID']
        require(completed['sessionID'] == restored['sessionID'] == session_id, 'session identity changed')
        journal = read_session_journal(state / 'state', session_id, call_id)
        report.update(status='PASS', sessionID=session_id, originalToolCallID=call_id, **journal,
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
