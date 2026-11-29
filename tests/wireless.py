#!/usr/bin/python3
"""Exercise discovery, QR/code pairing and reconnect through the real local API.

Uses an isolated fake ADB process, never changes a real phone's debugging settings.
"""
import http.client
import json
import os
from pathlib import Path
import secrets
import subprocess
import tempfile
import time

PROJECT = Path(__file__).resolve().parents[1]
FAKE_ADB = '''#!/usr/bin/python3
import json,os,sys,pathlib,socket
root=pathlib.Path(os.environ['LINKDESK_FAKE_ROOT'])
config=json.loads((root/'config.json').read_text())
args=sys.argv[1:]
port=int(args[1]) if args[:1]==['-P'] else 0
if args[:1]==['-P']: args=args[2:]
if args[:1]==['--one-device']: args=args[2:]
entry={'args':args}
if args and args[0]=='pair':
    entry['stdin']=sys.stdin.read().strip()
with (root/'calls.jsonl').open('a') as f: f.write(json.dumps(entry)+'\\n')
if args==['nodaemon','server']:
    channel=socket.socket();channel.bind(('127.0.0.1',port));channel.listen()
    while True:
        connection,_=channel.accept();connection.close()
elif args==['start-server'] or args==['kill-server']:
    pass
elif args==['devices','-l']:
    print('List of devices attached')
    print('REAL_USB_ID device usb:1 product:pixel model:Pixel_USB device:pixel transport_id:1')
    print('emulator-5554 device product:sdk model:sdk device:sdk transport_id:2')
    if config.get('connected'): print('adb-PHONE-GUID._adb-tls-connect._tcp device product:pixel model:Pixel_WiFi device:pixel transport_id:3')
elif args==['mdns','services']:
    print('List of discovered mdns services')
    if config.get('hideMdns'): sys.exit(0)
    print('adb-PHONE-GUID _adb-tls-connect._tcp. 192.168.1.20:39001')
    if config.get('pairName'): print(config['pairName']+' _adb-tls-pairing._tcp 192.168.1.20:39002')
elif args and args[0]=='pair':
    if len(args)!=2 or entry['stdin']!=config.get('expected'):
        print('pair rejected',file=sys.stderr);sys.exit(1)
    print('Successfully paired to '+args[1]+' [guid=PHONE-GUID]')
elif args and args[0]=='connect':
    config['connected']=True
    (root/'config.json').write_text(json.dumps(config))
    print('connected to '+args[1])
elif args and args[0]=='disconnect':
    config['connected']=False
    (root/'config.json').write_text(json.dumps(config))
    print('disconnected '+args[1])
elif len(args)>2 and args[0]=='-s' and args[2]=='get-state':
    print('device')
else:
    print('unexpected command',file=sys.stderr);sys.exit(1)
'''

with tempfile.TemporaryDirectory(prefix="linkdesk-wireless-") as tmp:
    root = Path(tmp)
    (root / "tools").mkdir()
    executable = root / "tools/adb"
    executable.write_text(FAKE_ADB)
    executable.chmod(0o755)
    config_path = root / "config.json"
    config_path.write_text(json.dumps({"connected": False}))
    token = secrets.token_hex(24)
    process = subprocess.Popen(["/usr/bin/python3", str(PROJECT / "backend/service.py"), "--tools", str(root / "tools"),
                                "--data", str(root / "data"), "--downloads", str(root / "downloads")],
                               env=dict(os.environ, LINKDESK_TOKEN=token, LINKDESK_FAKE_ROOT=str(root), PYTHONDONTWRITEBYTECODE="1"), stdout=subprocess.PIPE)
    try:
        port = json.loads(process.stdout.readline())["port"]
        def api(path, data=None):
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            c.request("GET" if data is None else "POST", path, None if data is None else json.dumps(data), {"Authorization": "Bearer " + token})
            response = c.getresponse()
            result = response.status, json.loads(response.read())
            c.close()
            return result
        def wait_for(predicate):
            deadline = time.time() + 14
            while time.time() < deadline:
                state = api("/state")[1]
                if predicate(state):
                    return state
                time.sleep(0.1)
            raise AssertionError("timed out waiting for wireless state")
        def config(**changes):
            current = json.loads(config_path.read_text())
            current.update(changes)
            staging = root / "config-new.json"
            staging.write_text(json.dumps(current))
            staging.replace(config_path)
        state = wait_for(lambda s: len(s["usb"]) == 1 and len(s["wirelessServices"]) == 1)
        assert state["usb"][0]["transport"] == "usb" and not state["wireless"]
        for endpoint in ("8.8.8.8:39001", "224.0.0.1:39001", "192.168.1.1:0", "192.168.1.1:70000", "-s", "192.168.1.1:39001; touch /tmp/bad", "example.com:39001"):
            assert api("/wireless/connect", {"endpoint": endpoint})[0] == 400
        assert api("/wireless/pair", {"endpoint": "192.168.1.20:39002", "code": "12345"})[0] == 400
        print("PASS: USB / mDNS discovery separated; emulator excluded; LAN endpoint and PIN validation", flush=True)

        assert api("/wireless/qr", {})[0] == 200
        state = api("/state")[1]
        payload = state["pairing"]["qr"]
        assert payload.startswith("WIFI:T:ADB;S:studio-") and payload.endswith(";;")
        name = payload.split(";S:")[1].split(";")[0]
        password = payload.split(";P:")[1].split(";")[0]
        assert "password" not in state["pairing"]
        # A different phone announcing a pairing server must not receive our QR secret.
        config(pairName="studio-other-phone", expected=password, hideMdns=True)
        fallback = [{"id": "adb-PHONE-GUID", "kind": "connect", "endpoint": "192.168.1.20:39001"},
                    {"id": "studio-other-phone", "kind": "pair", "endpoint": "192.168.1.20:39002"}]
        assert api("/wireless/discovery", {"services": fallback})[0] == 200
        time.sleep(2.2)
        calls = [json.loads(line) for line in (root / "calls.jsonl").read_text().splitlines()]
        assert not any(c["args"][0] == "pair" for c in calls)
        config(pairName=name)
        fallback[1]["id"] = name
        assert api("/wireless/discovery", {"services": fallback})[0] == 200
        state = wait_for(lambda s: len(s["wireless"]) == 1 and s["pairing"]["status"] == "connected")
        assert state["wireless"][0]["transport"] == "wifi"
        assert "qr" not in state["pairing"]
        calls = [json.loads(line) for line in (root / "calls.jsonl").read_text().splitlines()]
        pairing_call = next(c for c in calls if c["args"][0] == "pair")
        assert pairing_call["args"] == ["pair", "192.168.1.20:39002"]
        assert pairing_call["stdin"] == password and all(password not in arg for arg in pairing_call["args"])
        assert any(c["args"] == ["connect", "192.168.1.20:39001"] for c in calls)
        print("PASS: Android-compatible QR; discovery input when ADB mDNS is empty; matching instance only; secret via stdin; distinct connect port", flush=True)

        device_id = state["wireless"][0]["id"]
        assert api("/wireless/disconnect", {"device": device_id})[0] == 200
        wait_for(lambda s: not s["wireless"])
        config(pairName="adb-PHONE-GUID", expected="123456")
        assert api("/wireless/pair", {"endpoint": "192.168.1.20:39002", "code": "123456"})[0] == 200
        wait_for(lambda s: len(s["wireless"]) == 1)
        calls = [json.loads(line) for line in (root / "calls.jsonl").read_text().splitlines()]
        assert ["disconnect", device_id] in [c["args"] for c in calls]
        assert not any("tcpip" in c["args"] or c["args"] == ["disconnect"] for c in calls)
        print("PASS: pairing-code fallback / device-specific disconnect / no legacy tcpip changes", flush=True)
        assert "adb-PHONE-GUID" in json.loads((root / "data/wireless-trusted.json").read_text())
        process.terminate()
        process.wait(timeout=10)
        config(connected=False, pairName=None, hideMdns=False)
        before_pairs = sum(1 for c in calls if c["args"][0] == "pair")
        process = subprocess.Popen(["/usr/bin/python3", str(PROJECT / "backend/service.py"), "--tools", str(root / "tools"),
                                    "--data", str(root / "data"), "--downloads", str(root / "downloads")],
                                   env=dict(os.environ, LINKDESK_TOKEN=token, LINKDESK_FAKE_ROOT=str(root), PYTHONDONTWRITEBYTECODE="1"), stdout=subprocess.PIPE)
        port = json.loads(process.stdout.readline())["port"]
        assert api("/wireless/qr", {})[0] == 200
        wait_for(lambda s: len(s["wireless"]) == 1)
        new_calls = [json.loads(line) for line in (root / "calls.jsonl").read_text().splitlines()]
        assert sum(1 for c in new_calls if c["args"][0] == "pair") == before_pairs
        print("PASS: previously verified phone reconnects after app service restart without another pairing", flush=True)
    finally:
        process.terminate()
        process.wait(timeout=10)
