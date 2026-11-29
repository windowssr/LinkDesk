#!/usr/bin/python3
"""Observe real PTY progress, terminal failure, retry, and active-job retention."""
import importlib.util
import os
from pathlib import Path
import tempfile
import time

project = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("transfer_service", project / "backend/service.py")
service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(service)
with tempfile.TemporaryDirectory(prefix="linkdesk-progress-") as temp:
    root = Path(temp)
    executable = root / "adb"
    executable.write_text('''#!/usr/bin/python3
import os,sys,time,pathlib
assert os.isatty(1), 'ADB output must be a terminal'
if (pathlib.Path(__file__).parent/'fail').exists():
    print('adb: error: device offline',flush=True);sys.exit(1)
for value in (10,35,70,100):
    print('\\r[ %d%%] test.bin'%value,end='',flush=True)
    time.sleep(0.12)
print('\\n1 file pushed',flush=True)
''')
    executable.chmod(0o755)
    service.TOOLS = root
    service.USB = [{"id": "fixture-device", "status": "device"}]
    def copy(job):
        job["_clock"] = time.monotonic()
        service.adb_transfer("fixture-device", ["push", "source", "destination"], job, 0, 1024, 1024)
        return "copied"
    def job(jid):
        return next(j for j in service.JOBS if j["id"] == jid)
    def done(jid):
        for _ in range(200):
            found = job(jid)
            if found["status"] != "running":
                return found
            time.sleep(0.02)
        raise AssertionError("job timeout")
    jid = service.new_job("test transfer", copy)["job"]
    observed = []
    while job(jid)["status"] == "running":
        observed.append((job(jid)["progress"], job(jid).get("bytesDone", 0)))
        time.sleep(0.02)
    assert any(0 < fraction < 1 and 0 < count < 1024 for fraction, count in observed)
    assert job(jid)["status"] == "done" and job(jid)["bytesDone"] == 1024
    assert job(jid)["progress"] == 1 and job(jid)["rate"] > 0
    print("PASS: ADB receives a real PTY; progress, byte count and speed observed before completion")
    (root / "fail").touch()
    failed_id = service.new_job("test failure", copy)["job"]
    failure = done(failed_id)
    assert failure["status"] == "error" and "device offline" in failure["detail"] and failure["retryable"]
    (root / "fail").unlink()
    retried = service.retry_transfer({"id": failed_id})["job"]
    assert retried != failed_id and done(retried)["status"] == "done"
    print("PASS: transport failure is visible; retry creates a fresh task and completes")
    import threading
    hold = threading.Event()
    active = service.new_job("held transfer", lambda j: hold.wait(3))["job"]
    service.clear_finished({})
    assert [j["id"] for j in service.JOBS] == [active]
    hold.set()
    done(active)
    print("PASS: clearing finished records preserves active transfers")
