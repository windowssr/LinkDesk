#!/usr/bin/python3
"""Verify the real Wi-Fi transport using the running app's isolated ADB server."""
import hashlib
import importlib.util
import os
from pathlib import Path
import shlex
import tempfile
import time

os.environ["PYTHONDONTWRITEBYTECODE"] = "1"
project = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("linkdesk_service", project / "backend/service.py")
service = importlib.util.module_from_spec(spec)
spec.loader.exec_module(service)
service.TOOLS = project / "tools/scrcpy-macos-aarch64-v5.0.1"
port = int((Path.home() / "Library/Application Support/LinkDesk/network-adb.port").read_text())
raw = service.adb_command(["-P", str(port), "devices", "-l"])
_, phones = service.parse_devices(raw.decode())
phones = [d for d in phones if d["status"] == "device"]
assert phones, "no connected Wi-Fi phone"
device = phones[0]
device["adbPort"] = port
service.WIRELESS = [device]

def wait_job(jid):
    for _ in range(200):
        job = next(j for j in service.JOBS if j["id"] == jid)
        if job["status"] != "running":
            assert job["status"] == "done", job["detail"]
            return
        time.sleep(0.1)
    raise AssertionError("transfer timeout")

remote = None
with tempfile.TemporaryDirectory(prefix="linkdesk-wifi-check-") as tmp:
    root = Path(tmp)
    fixture = root / "LinkDesk WiFi 验证.bin"
    payload = b"LinkDesk WiFi real transport\x00\xff\n" * 4096
    fixture.write_bytes(payload)
    before = {f["id"] for f in service.list_phone(device["id"], "/sdcard/Download")["files"]}
    try:
        wait_job(service.send_usb({"device": device["id"], "paths": [str(fixture)]})["job"])
        files = service.list_phone(device["id"], "/sdcard/Download")["files"]
        new = [f for f in files if f["id"] not in before and f["name"].startswith("LinkDesk WiFi 验证_")]
        assert len(new) == 1
        remote = new[0]["id"]
        output = root / "returned"
        output.mkdir()
        wait_job(service.pull_usb({"device": device["id"], "path": remote, "destination": str(output)})["job"])
        assert hashlib.sha256(next(output.iterdir()).read_bytes()).digest() == hashlib.sha256(payload).digest()
        assert all(j["title"].endswith("Wi-Fi") for j in service.JOBS)
        print("PASS: REAL Wi-Fi phone push -> directory listing -> pull; SHA-256 equal; USB transport unused")
    finally:
        if remote:
            service.adb(device["id"], ["shell", "rm", "--", shlex.quote(remote)])
            print("Removed only the generated phone test file")
