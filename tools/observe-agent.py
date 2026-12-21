#!/usr/bin/env python3
"""Drive the real AgentExample executable and observe its files and SQLite store externally."""
import argparse
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import select
import signal
import sqlite3
import subprocess
import uuid


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def read_store(root):
    database = root / "session/native-agent.sqlite3"
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True, timeout=3)) as db:
        db.execute("BEGIN")
        require(db.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "SQLite integrity")
        require(not db.execute("PRAGMA foreign_key_check").fetchall(), "foreign key violation")
        status, revision, count, wait = db.execute(
            "SELECT status, revision, message_count, wait_state FROM sessions WHERE session_id='example'"
        ).fetchone()
        messages = [json.loads(row[0]) for row in db.execute(
            "SELECT payload FROM session_messages WHERE session_id='example' ORDER BY ordinal")]
        require(len(messages) == count, "message count mismatch")
        effects = [(key, state, json.loads(payload)) for key, state, payload in db.execute(
            "SELECT effect_key,status,payload FROM session_effects WHERE session_id='example' AND scope='tool_call'")]
        return dict(status=status, revision=revision, request=json.loads(wait)["approvalRequest"]["id"] if wait else None,
                    messages=messages, effects=effects)


def file_identity(path, expected):
    require(path.is_file() and not path.is_symlink(), "expected a regular note")
    data = path.read_bytes()
    require(data == expected, "unexpected note bytes")
    stat = path.stat()
    return dict(inode=stat.st_ino, mtime_ns=stat.st_mtime_ns, sha256=hashlib.sha256(data).hexdigest())


def observe(binary, root, scenario, log):
    note = root / "note.txt"
    origin = root / ".note-origin"
    text = "실행 기록 · " + uuid.uuid4().hex
    expected = text.encode()

    def record(**fields):
        print(json.dumps(dict(scenario=scenario, **fields), ensure_ascii=False), file=log, flush=True)

    def invoke(action, *args, reject=None):
        process = subprocess.run([binary, action, root, *args], capture_output=True, text=True, timeout=30)
        record(action=action, arguments=args, exit=process.returncode, stdout=process.stdout.strip(),
               stderr=process.stderr.strip()[:500])
        if reject:
            require(process.returncode == 1 and reject in process.stdout, f"{action} was not rejected as expected")
        else:
            require(process.returncode == 0, f"{action} failed")
            return json.loads(process.stdout)

    def inspect(store):
        result = invoke("inspect")
        effect = store["effects"][0][1] if store["effects"] else ""
        require((result["status"], result["revision"], result["messages"], result["receipt"],
                 result["request"], result["uncertain"], result["processAttempts"]) ==
                (store["status"], store["revision"], len(store["messages"]), effect,
                 store["request"] or "", effect == "started", 0), "inspection differs from SQLite")
        if store["request"] or effect == "started":
            call = store["messages"][-1]["toolCalls"][0]
            require((result["call"], result["tool"], result["text"]) ==
                    (call["id"], call["name"], text), "inspection lost the requested action")
        else:
            require(not any(result[k] for k in ("call", "tool", "text")), "stale pending action")
        return result

    prepared = invoke("prepare", text)
    before = read_store(root)
    key = before["request"]
    require(prepared["processAttempts"] == 0 and before["status"] == "waiting" and key
            and not before["effects"] and not os.path.lexists(note) and not os.path.lexists(origin), "early write")
    require(before["messages"][-1]["toolCalls"][0]["arguments"]["text"] == text, "proposal changed")
    inspect(before)
    invoke("approve", key + "-stale", reject="does not match")
    require(read_store(root) == before and not note.exists(), "stale approval changed state")

    if scenario in ("preexisting", "linked"):
        previous = expected if scenario == "linked" else "기존 메모".encode()
        note.write_bytes(previous)
        if scenario == "linked":
            os.link(note, origin)
        original = file_identity(note, previous)
        invoke("approve", key, reject="not confirmed")
        failed = read_store(root)
        require(len(failed["effects"]) == 1 and failed["effects"][0][1] == "failed", "false success")
        inspect(failed)
        invoke("confirm", failed["effects"][0][0], reject="No matching")
        require(read_store(root) == failed and file_identity(note, previous) == original, "existing file changed")
        if scenario == "linked":
            require(file_identity(origin, previous) == original, "existing origin changed")
        else:
            require(not os.path.lexists(origin), "rejected create left staged note bytes")
        record(action="creation-rejected", file=original, receipt="failed", originPreserved=True)
        return
    if scenario == "deny":
        require(invoke("deny", key)["processAttempts"] == 0, "denial called the writer")
    elif scenario == "approve":
        require(invoke("approve", key)["processAttempts"] == 1, "approval must call the writer once")
    else:
        with subprocess.Popen([binary, "approve-paused", root, key], stdout=subprocess.PIPE,
                              stdin=subprocess.PIPE) as child:
            try:
                require(select.select([child.stdout], [], [], 30)[0], "write timeout")
                require(child.stdout.readline() == b"written-before-receipt\n", "missing write boundary")
                original = file_identity(note, expected)
                pending = read_store(root)
                require(len(pending["effects"]) == 1 and pending["effects"][0][1] == "started", "missing receipt")
                record(action="before-kill", pid=child.pid, file=original, revision=pending["revision"],
                       effect=pending["effects"][0][:2])
                invoke("approve", key, reject="sessionBusy")
            finally:
                child.kill()
                code = child.wait(timeout=10)
                record(action="kill", pid=child.pid, exit=code)
        require(code == -signal.SIGKILL, "writer did not die at the requested boundary")
        require(read_store(root) == pending, "process death changed the pending record")
        recovered = inspect(pending)
        invoke("resume", reject="reconciliation")
        require(read_store(root) == pending and file_identity(note, expected) == original, "automatic replay")
        call = recovered["call"]
        require(call == pending["effects"][0][0], "wrong recovery call")
        invoke("confirm", call + "-stale", reject="No matching")
        if scenario == "changed":
            # Keep the original inode and deliberately substitute an equal copy.
            saved = root / "original"
            note.rename(saved)
            note.write_bytes(expected)
            try:
                require(file_identity(note, expected)["inode"] != original["inode"], "copy aliases original")
                invoke("confirm", call, reject="No matching")
                require(read_store(root) == pending, "unrelated file was accepted")
                record(action="copy-rejected", file=file_identity(note, expected))
            finally:
                saved.replace(note)
        require(invoke("confirm", call)["processAttempts"] == 0, "reconciliation replayed the writer")
        confirmed = read_store(root)
        invoke("confirm", call, reject="No matching")
        require(read_store(root) == confirmed, "duplicate confirmation changed the database")
        require(file_identity(note, expected) == original, "recovery changed the file")

    final = read_store(root)
    require(final["status"] == "completed" and not final["request"], "unfinished session")
    results = [m for m in final["messages"] if m["role"] == "tool"]
    require(len(results) == 1, "tool transcript mismatch")
    reply = final["messages"][-1]
    require(reply["role"] == "assistant" and not reply.get("toolCalls")
            and reply["content"] == results[0]["content"] and bool(reply["content"]),
            "final answer differs from the actual tool result")
    identity = None
    if scenario == "deny":
        require(not os.path.lexists(note) and not os.path.lexists(origin) and not final["effects"]
                and results[0]["metadata"]["isError"], "denial mismatch")
    else:
        identity = file_identity(note, expected)
        require(len(final["effects"]) == 1, "receipt count")
        key_id, status, effect = final["effects"][0]
        require(status == "completed" and effect["input"]["arguments"]["text"] == text
                and results[0]["toolCallID"] == key_id and results[0]["content"] == "saved", "wrong receipt")
    invoke("approve", key, reject="sessionWaiting")
    inspect(final)
    require(read_store(root) == final, "duplicate approval changed the database")
    require((file_identity(note, expected) == identity) if identity else not note.exists(), "late file change")
    record(action="reopened", revision=final["revision"], file=identity, status=final["status"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    destination = args.output.resolve()
    destination.mkdir(mode=0o700)
    with (destination / "observations.jsonl").open("x") as log:
        for case in ("approve", "deny", "recover", "changed", "preexisting", "linked"):
            observe(args.binary.resolve(), destination / case, case, log)
            print(case, "observed", flush=True)


if __name__ == "__main__":
    main()
