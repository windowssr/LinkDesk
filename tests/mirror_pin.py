#!/usr/bin/python3
"""Pin commands are scoped to owned mirror processes and require matching ACKs."""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
from pathlib import Path
import tempfile
import time
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('linkdesk_pin', Path(__file__).resolve().parents[1] / 'backend/service.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

class Mirror:
    pid = 424242
    running = True
    def poll(self):
        return None if self.running else 0

def wait_command(path, previous=None):
    deadline = time.monotonic() + 2
    while time.monotonic() < deadline:
        try:
            command = json.loads(path.read_text())
            if command['request'] != previous:
                return command
        except (OSError, ValueError):
            pass
        time.sleep(0.01)
    raise AssertionError('command not written')

with tempfile.TemporaryDirectory(prefix='linkdesk-pin-') as temp, ThreadPoolExecutor() as pool:
    path = Path(temp) / 'control.json'
    state_path = Path(str(path) + '.state')
    process = Mirror()
    m.MIRRORS['owned-phone'] = process
    m.MIRROR_CONTROLS['owned-phone'] = {'path': path, 'pinned': False}
    for pinned in [True, False]:
        previous = json.loads(path.read_text())['request'] if path.exists() else None
        future = pool.submit(m.set_mirror_pinned, {'device': 'owned-phone', 'pinned': pinned})
        command = wait_command(path, previous)
        state_path.write_text(json.dumps(dict(command, pid=process.pid + 1)))
        time.sleep(0.1)
        assert not future.done(), 'foreign PID acknowledgement accepted'
        state_path.write_text(json.dumps(dict(command, pid=process.pid)))
        assert future.result(timeout=2) == {'ok': True, 'pinned': pinned}
        assert m.mirror_session('owned-phone', process)['pinned'] is pinned
        assert path.stat().st_mode & 0o777 == 0o600
    before = path.read_bytes()
    for data in [{'device': 'foreign', 'pinned': True}, {'device': '', 'pinned': True},
                 *({'device': 'owned-phone', 'pinned': bad} for bad in [None, 1, 'true', {}])]:
        try:
            m.set_mirror_pinned(data)
        except ValueError:
            pass
        else:
            raise AssertionError('invalid pin request accepted')
    assert path.read_bytes() == before
    # A delayed native response after an HTTP timeout must still reconcile state.
    with patch.object(m.time, 'monotonic', side_effect=[0, 4]):
        try:
            m.set_mirror_pinned({'device': 'owned-phone', 'pinned': True})
        except ValueError:
            pass
        else:
            raise AssertionError('unacknowledged pin accepted')
    state_path.write_text(json.dumps(dict(json.loads(path.read_text()), pid=process.pid)))
    assert m.mirror_session('owned-phone', process)['pinned'] is True
    process.running = False
    try:
        m.set_mirror_pinned({'device': 'owned-phone', 'pinned': False})
    except ValueError:
        pass
    else:
        raise AssertionError('closed mirror accepted')
print('PASS: pin/unpin ACK, PID isolation, invalid input, closed sessions and late-response state reconciliation')
