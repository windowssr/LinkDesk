#!/usr/bin/python3
"""End-to-end checks against real HTTPS/loopback servers, optional attached USB phone."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import shlex
import ssl
import subprocess
import tempfile
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PROJECT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--usb", action="store_true")
args = parser.parse_args()
token = secrets.token_hex(32)
context = ssl._create_unverified_context()  # Only for this local test server.

with tempfile.TemporaryDirectory(prefix="linkdesk-test-") as root:
    root = Path(root)
    p = subprocess.Popen(["/usr/bin/python3", str(PROJECT / "backend/service.py"), "--tools", str(PROJECT / "tools/scrcpy-macos-aarch64-v5.0.1"),
                          "--data", str(root / "data"), "--downloads", str(root / "received")],
                         env=dict(os.environ, LINKDESK_TOKEN=token, PYTHONDONTWRITEBYTECODE="1"), stdout=subprocess.PIPE)
    try:
        port = json.loads(p.stdout.readline())["port"]
        def control(path, data=None, auth=True, origin=None):
            c = http.client.HTTPConnection("127.0.0.1", port, timeout=25)
            headers = {"Authorization": "Bearer " + token} if auth else {}
            if origin:
                headers["Origin"] = origin
            c.request("GET" if data is None else "POST", path, None if data is None else json.dumps(data), headers)
            r = c.getresponse()
            status, payload = r.status, json.loads(r.read())
            c.close()
            return status, payload
        def lan(path, data=None, raw=None):
            c = http.client.HTTPSConnection("127.0.0.1", 53317, context=context, timeout=100)
            c.request("GET" if data is None and raw is None else "POST", "/api/localsend/v2/" + path,
                      raw if raw is not None else None if data is None else json.dumps(data), {"Content-Type": "application/json"})
            r = c.getresponse()
            status, payload = r.status, json.loads(r.read())
            c.close()
            return status, payload
        def wait_job(jid):
            deadline = time.time() + 45
            while time.time() < deadline:
                state = control("/state")[1]
                job = next((j for j in state["jobs"] if j["id"] == jid), None)
                if job and job["status"] != "running":
                    assert job["status"] == "done", job
                    return job
                time.sleep(0.2)
            raise AssertionError("job timeout")
        for _ in range(60):
            state = control("/state")[1]
            if state["lanReady"]:
                break
            time.sleep(0.1)
        assert state["lanReady"], state["lanError"]
        assert control("/state", auth=False)[0] == 403
        assert control("/offer", {}, origin="https://example.org")[0] == 403
        info = lan("info")[1]
        assert info["protocol"] == "https"
        print("PASS: local API authentication / browser Origin rejection / LocalSend HTTPS info", flush=True)

        payload = b"LinkDesk integration \x00\xff\n" * 4096
        meta = {"f": {"id": "f", "fileName": "../../linkdesk-test.bin", "size": len(payload), "fileType": "application/octet-stream", "sha256": hashlib.sha256(payload).hexdigest()}}
        def prepare(accept, files=meta):
            existing = set((root / "received").glob("*"))
            box = []
            worker = threading.Thread(target=lambda: box.append(lan("prepare-upload", {"info": dict(info, alias="Integration test"), "files": files})))
            worker.start()
            for _ in range(100):
                offers = control("/state")[1]["offers"]
                if offers:
                    break
                time.sleep(0.05)
            assert offers, "no consent prompt"
            assert set((root / "received").glob("*")) == existing, "data written before consent"
            assert control("/offer", {"id": offers[0]["id"], "accept": accept})[0] == 200
            worker.join(10)
            assert not worker.is_alive()
            return box[0]
        assert prepare(False)[0] == 403
        status, session = prepare(True)
        assert status == 200
        query = urllib.parse.urlencode({"sessionId": session["sessionId"], "fileId": "f", "token": "bad"})
        assert lan("upload?" + query, raw=b"")[0] == 403
        query = urllib.parse.urlencode({"sessionId": session["sessionId"], "fileId": "f", "token": session["files"]["f"]})
        assert lan("upload?" + query, raw=b"")[0] == 400
        assert lan("upload?" + query, raw=payload)[0] == 200
        assert lan("upload?" + query, raw=b"")[0] == 403
        saved = root / "received/linkdesk-test.bin"
        assert saved.read_bytes() == payload
        assert not (root / "linkdesk-test.bin").exists()
        _, session = prepare(True)
        query = urllib.parse.urlencode({"sessionId": session["sessionId"], "fileId": "f", "token": session["files"]["f"]})
        assert lan("upload?" + query, raw=payload)[0] == 200
        assert saved.read_bytes() == payload
        duplicate = root / "received/linkdesk-test (1).bin"
        assert duplicate.read_bytes() == payload
        duplicate.unlink()
        saved.unlink()
        print("PASS: explicit consent / reject / token / size / replay / path traversal / duplicate names / binary round-trip", flush=True)
        # Wrong hash must leave no final or partial file.
        _, session = prepare(True)
        query = urllib.parse.urlencode({"sessionId": session["sessionId"], "fileId": "f", "token": session["files"]["f"]})
        assert lan("upload?" + query, raw=b"x" * len(payload))[0] == 422
        assert not list((root / "received").iterdir())
        print("PASS: SHA-256 mismatch rejected; no partial file left behind", flush=True)
        # Independent receiver implements the two LocalSend wire endpoints.
        cert, key = root / "peer.pem", root / "peer-key.pem"
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=ProtocolTest",
                        "-out", str(cert), "-keyout", str(key)], capture_output=True, check=True)
        received, requests = [], []
        class Receiver(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                requests.append(self.path)
                if self.path.endswith("prepare-upload"):
                    data = json.loads(body)
                    assert data["info"]["protocol"] == "https"
                    self.server.ids = list(data["files"])
                    response = {"sessionId": "test-session", "files": {fid: "test-token" for fid in self.server.ids}}
                else:
                    q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                    assert q["sessionId"] == ["test-session"] and q["token"] == ["test-token"]
                    assert q["fileId"][0] in self.server.ids
                    received.append(body)
                    response = {}
                raw = json.dumps(response).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)
        receiver = ThreadingHTTPServer(("127.0.0.1", 0), Receiver)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(str(cert), str(key))
        receiver.socket = tls.wrap_socket(receiver.socket, server_side=True)
        threading.Thread(target=receiver.serve_forever, daemon=True).start()
        try:
            fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
            peer_info = dict(info, fingerprint=fingerprint, port=receiver.server_port, alias="Independent test receiver")
            assert lan("register", peer_info)[0] == 200
            fixture = root / "outgoing-test.bin"
            fixture.write_bytes(payload)
            status, job = control("/send-lan", {"peer": fingerprint, "paths": [str(fixture)]})
            assert status == 200
            wait_job(job["job"])
            assert received == [payload]
            fake_fingerprint = "0" * 64
            assert lan("register", dict(peer_info, fingerprint=fake_fingerprint))[0] == 200
            status, job = control("/send-lan", {"peer": fake_fingerprint, "paths": [str(fixture)]})
            assert status == 200
            for _ in range(100):
                failed = next(j for j in control("/state")[1]["jobs"] if j["id"] == job["job"])
                if failed["status"] != "running":
                    break
                time.sleep(0.05)
            assert failed["status"] == "error" and "证书" in failed["detail"]
            assert len(requests) == 2, "metadata sent before certificate pin validation"
            print("PASS: outgoing LocalSend stream to independent TLS receiver; certificate pin mismatch blocked before metadata", flush=True)
        finally:
            receiver.shutdown()
            receiver.server_close()
        if args.usb:
            for _ in range(50):
                phones = [d for d in control("/state")[1]["usb"] if d["status"] == "device"]
                if phones:
                    break
                time.sleep(0.1)
            assert phones, "no authorized USB phone"
            serial = phones[0]["id"]
            # Include spaces, Unicode and a quote to exercise ADB argument handling.
            fixture = root / "LinkDesk 测试 ' USB.bin"
            fixture.write_bytes(payload)
            before = {f["id"] for f in control("/phone-files?" + urllib.parse.urlencode({"device": serial, "path": "/sdcard/Download"}))[1]["files"]}
            status, result = control("/send-usb", {"device": serial, "paths": [str(fixture)]})
            assert status == 200, result
            wait_job(result["job"])
            after = control("/phone-files?" + urllib.parse.urlencode({"device": serial, "path": "/sdcard/Download"}))[1]["files"]
            added = [f for f in after if f["id"] not in before and f["name"].startswith("LinkDesk 测试 ' USB_")]
            assert len(added) == 1, added
            out = root / "usb-return"
            out.mkdir()
            status, result = control("/pull-usb", {"device": serial, "path": added[0]["id"], "destination": str(out)})
            assert status == 200, result
            wait_job(result["job"])
            assert next(out.iterdir()).read_bytes() == payload
            # Remove only the exact test file this script just created.
            subprocess.run([str(PROJECT / "tools/scrcpy-macos-aarch64-v5.0.1/adb"), "-s", serial,
                            "shell", "rm", "--", shlex.quote(added[0]["id"])], check=True, capture_output=True)
            print("PASS: REAL PHONE USB push -> list -> pull; binary hash equal; test file removed", flush=True)
        # Quitting in the middle of an incoming file must not leave disk debris.
        _, session = prepare(True)
        query = urllib.parse.urlencode({"sessionId": session["sessionId"], "fileId": "f", "token": session["files"]["f"]})
        partial = http.client.HTTPSConnection("127.0.0.1", 53317, context=context, timeout=10)
        partial.connect()
        partial.putrequest("POST", "/api/localsend/v2/upload?" + query)
        partial.putheader("Content-Length", str(len(payload)))
        partial.endheaders()
        partial.send(payload[:16])
        for _ in range(100):
            if list((root / "received").glob(".linkdesk-*.partial")):
                break
            time.sleep(0.02)
        assert list((root / "received").glob(".linkdesk-*.partial")), "partial upload did not start"
        p.terminate()
        p.wait(timeout=10)
        partial.close()
        assert not list((root / "received").iterdir()), "partial file left on quit"
        print("PASS: quitting during an unfinished upload removes the partial file", flush=True)
    finally:
        p.terminate()
        p.wait(timeout=10)
