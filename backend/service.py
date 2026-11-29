#!/usr/bin/python3
"""LinkDesk local service. Standard library only; LocalSend protocol v2 + USB."""
import argparse
from contextlib import ExitStack
import hashlib
import http.client
import ipaddress
import json
import mimetypes
import os
import re
import pty
import select
from pathlib import Path
import secrets
import shlex
import shutil
import signal
import socket
import ssl
import struct
import subprocess
import threading
import time
import unicodedata
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "2.0"
GROUP, LAN_PORT = "224.0.0.167", 53317
LOCK = threading.RLock()
STOP = threading.Event()
USB = []
WIRELESS = []
WIRELESS_SERVICES = []
BONJOUR_SERVICES = []
BONJOUR_UPDATED = 0
PAIR = {"status": "idle", "detail": "手机和 Mac 连接同一 Wi-Fi"}
PEERS = {}
OFFERS = {}
SESSIONS = {}
JOBS = []
RETRIES = {}
WECHAT_RUNNING = set()
WECHAT_IMAGES = set()
MIRRORS = {}
MIRROR_CONTROLS = {}
CHILDREN = set()
STAGING = set()
LAN_ERROR = ""
USB_ERROR = ""
LAN_READY = False
ROOT = None
TOOLS = None
TOKEN = None
INFO = {}
DOWNLOADS = None
CERT = None
NETWORK_ADB_PORT = None
NETWORK_ADB_PROCESS = None
TRUSTED_WIRELESS = set()
RECONNECT_AFTER = {}
RECONNECT_SUSPENDED = False
MDNS_SERVICES = []
MDNS_THREAD = None
MDNS_TYPES = ("_adb-tls-pairing._tcp.local.", "_adb-tls-connect._tcp.local.")


def dns_name(packet, offset):
    """Read a bounded DNS name, including compressed labels; reject pointer loops."""
    labels, visited, end = [], set(), None
    for _ in range(128):
        if offset >= len(packet) or offset in visited:
            raise ValueError("invalid DNS name")
        visited.add(offset)
        size = packet[offset]
        if size & 0xc0 == 0xc0:
            if offset + 1 >= len(packet):
                raise ValueError("truncated DNS pointer")
            if end is None:
                end = offset + 2
            offset = ((size & 0x3f) << 8) | packet[offset + 1]
            continue
        if size & 0xc0 or size > 63 or offset + size + 1 > len(packet):
            raise ValueError("invalid DNS label")
        offset += 1
        if not size:
            return ".".join(labels) + ".", end if end is not None else offset
        labels.append(packet[offset:offset + size].decode("utf-8", "strict"))
        if sum(len(label) + 1 for label in labels) > 255:
            raise ValueError("DNS name too long")
        offset += size
    raise ValueError("DNS name too deep")


def dns_records(packet):
    if len(packet) < 12:
        raise ValueError("truncated DNS header")
    _, flags, questions, answers, authority, additional = struct.unpack_from("!6H", packet)
    count = answers + authority + additional
    if not flags & 0x8000 or flags & 0x780f or questions + count > 512:
        return []
    offset, result = 12, []
    for _ in range(questions):
        _, offset = dns_name(packet, offset)
        offset += 4
    for _ in range(count):
        name, offset = dns_name(packet, offset)
        kind, cls, ttl, length = struct.unpack_from("!HHIH", packet, offset)
        offset += 10
        end = offset + length
        if end > len(packet):
            raise ValueError("truncated DNS record")
        value = None
        if cls & 0x7fff == 1:
            if kind == 12:
                value, used = dns_name(packet, offset)
                if used > end: raise ValueError("invalid PTR length")
            elif kind == 33 and length >= 7:
                port = struct.unpack_from("!H", packet, offset + 4)[0]
                host, used = dns_name(packet, offset + 6)
                if used > end: raise ValueError("invalid SRV length")
                value = (port, host)
            elif kind == 1 and length == 4:
                value = socket.inet_ntoa(packet[offset:end])
        if value is not None:
            result.append((name.lower(), kind, ttl, value))
        offset = end
    return result


def dns_query(names, unicast=True):
    packet = struct.pack("!6H", 0, 0, len(names), 0, 0, 0)
    for name, kind in names:
        packet += b"".join(bytes([len(label)]) + label.encode("utf-8") for label in name.rstrip(".").split(".")) + b"\0"
        # Request unicast answers at our ephemeral socket. No shared port 5353 is needed.
        packet += struct.pack("!HH", kind, 0x8001 if unicast else 1)
    return packet


def discovered_dns(cache, now):
    services, missing = [], set()
    for key, (expiry, value) in list(cache.items()):
        name, kind = key[:2]
        if expiry <= now or kind != 12 or name not in MDNS_TYPES:
            continue
        instance = value
        srv = cache.get((instance.lower(), 33))
        if not srv or srv[0] <= now:
            missing.add((instance, 33)); continue
        port, host = srv[1]
        address = cache.get((host.lower(), 1))
        if not address or address[0] <= now:
            missing.add((host, 1)); continue
        try:
            endpoint = lan_endpoint(address[1] + ":" + str(port))
        except ValueError:
            continue
        suffix = "." + name
        if not instance.lower().endswith(suffix):
            continue
        service_name = instance[:-len(suffix)]
        if service_name and len(service_name) < 256:
            services.append({"id": service_name, "kind": "pair" if "pairing" in name else "connect", "endpoint": endpoint})
    return services, missing


def discover_android_dns():
    global MDNS_SERVICES
    cache, next_query = {}, 0
    with ExitStack() as stack:
        channel = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
        channel.bind(("0.0.0.0", 0))
        channels = [channel]
        try:
            multicast = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_DGRAM))
            multicast.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if hasattr(socket, "SO_REUSEPORT"):
                multicast.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
            multicast.bind(("", 5353))
            multicast.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP,
                                 socket.inet_aton("224.0.0.251") + socket.inet_aton("0.0.0.0"))
            multicast.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
            channels.append(multicast)
        except OSError:
            pass  # Unicast discovery remains available if shared 5353 is unavailable.
        while not STOP.is_set():
            now = time.monotonic()
            cache = {key: entry for key, entry in cache.items() if entry[0] > now}
            # A paired phone may answer its exact SRV name without repeating a
            # PTR announcement. Query known identities directly after restart.
            for guid in list(TRUSTED_WIRELESS):
                if re.fullmatch(r"[A-Za-z0-9_-]{1,200}", guid):
                    full = guid + "." + MDNS_TYPES[1]
                    cache[(MDNS_TYPES[1], 12, full.lower())] = (now + 5, full)
            services, missing = discovered_dns(cache, now)
            with LOCK:
                MDNS_SERVICES = services
            if now >= next_query:
                names = [(name, 12) for name in MDNS_TYPES] + sorted(missing)[:20]
                for target in channels:
                    for question in names:
                        try:
                            target.sendto(dns_query([question], unicast=target is channel), ("224.0.0.251", 5353))
                        except OSError:
                            pass
                next_query = now + 3
            try:
                readable, _, _ = select.select(channels, [], [], 0.75)
                for source in readable:
                    packet, _ = source.recvfrom(65535)
                    for name, kind, ttl, value in dns_records(packet):
                        key = (name, kind, value.lower()) if kind == 12 else (name, kind)
                        if ttl == 0:
                            cache.pop(key, None)
                        elif key in cache or len(cache) < 512:
                            cache[key] = (time.monotonic() + min(ttl, 120), value)
            except (OSError, ValueError, UnicodeError, struct.error):
                continue


def safe_name(name):
    name = unicodedata.normalize("NFC", str(name)).replace("\\", "/").split("/")[-1]
    name = "".join(c for c in name if ord(c) >= 32 and c not in "\x7f")
    if name in ("", ".", "..") or len(name.encode("utf-8")) > 240:
        raise ValueError("文件名无效或过长")
    return name


def phone_path(path):
    path = str(path)
    # Confine browsing to shared user storage; never run a caller-supplied command.
    if not path.startswith("/sdcard/") or ".." in path.split("/") or "\x00" in path:
        raise ValueError("仅支持手机共享存储中的文件")
    return path.rstrip("/")


def adb_command(args, timeout=30, input_text=None):
    environment = dict(os.environ)
    if "--one-device" in args and "start-server" in args:
        environment["ADB_MDNS_AUTO_CONNECT"] = ""
    process = subprocess.Popen([str(TOOLS / "adb")] + args, stdin=subprocess.PIPE if input_text is not None else subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=environment)
    with LOCK:
        CHILDREN.add(process)
    try:
        try:
            stdout, stderr = process.communicate(None if input_text is None else input_text.encode(), timeout=timeout)
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate()
            raise RuntimeError("手机响应超时，请检查数据线和手机授权")
        if process.returncode:
            raise RuntimeError(stderr.decode("utf-8", "replace").strip()[-600:] or "手机操作失败")
        return stdout
    finally:
        with LOCK:
            CHILDREN.discard(process)


def adb(serial, args, timeout=30):
    if not serial or not any(d["id"] == serial and d["status"] == "device" for d in USB + WIRELESS):
        raise ValueError("请先通过 USB 或无线调试连接手机")
    device = next(d for d in USB + WIRELESS if d["id"] == serial and d["status"] == "device")
    prefix = ["-P", str(device["adbPort"])] if device.get("adbPort") else []
    return adb_command(prefix + ["-s", serial] + args, timeout)


def ensure_network_adb():
    global NETWORK_ADB_PORT, NETWORK_ADB_PROCESS, MDNS_THREAD
    with LOCK:
        if NETWORK_ADB_PORT is not None:
            try:
                with socket.create_connection(("127.0.0.1", NETWORK_ADB_PORT), timeout=0.2):
                    return NETWORK_ADB_PORT
            except OSError:
                pass
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        # Keep wireless discovery independent of an old/shared ADB server.
        # The impossible USB serial avoids claiming the phone from USB tools.
        # Run as a direct child instead of ADB's detached start-server daemon.
        # This preserves the app's process ownership and local-network attribution.
        helper = TOOLS.parent.parent / "Helpers/LinkDesk Network.app"
        process = None
        if helper.is_dir():
            subprocess.run(["/usr/bin/open", "-g", "-n", "-a", str(helper), "--args", "--port", str(port), "--owner", str(os.getpid())],
                           check=True, capture_output=True, timeout=8)
        else:
            environment = dict(os.environ, ADB_MDNS_AUTO_CONNECT="")
            log = open(ROOT / "wireless-adb.log", "wb")
            try:
                process = subprocess.Popen([str(TOOLS / "adb"), "-P", str(port), "--one-device", "linkdesk-wireless-only", "nodaemon", "server"],
                                           stdin=subprocess.DEVNULL, stdout=log, stderr=log, env=environment)
            finally:
                log.close()
            CHILDREN.add(process)
        deadline = time.monotonic() + 5
        while True:
            if process is not None and process.poll() is not None:
                CHILDREN.discard(process)
                raise ValueError("无线连接服务未能启动，请退出并重新打开 LinkDesk")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                    break
            except OSError:
                if time.monotonic() >= deadline:
                    if process is not None:
                        process.terminate()
                        process.wait(timeout=2)
                        CHILDREN.discard(process)
                    raise ValueError("无线连接服务启动超时，请重新打开 LinkDesk")
                time.sleep(0.05)
        NETWORK_ADB_PROCESS = process
        NETWORK_ADB_PORT = port
        (ROOT / "network-adb.port").write_text(str(port))
        if MDNS_THREAD is None or not MDNS_THREAD.is_alive():
            MDNS_THREAD = threading.Thread(target=discover_android_dns, daemon=True)
            MDNS_THREAD.start()
        return port


def network_adb(args, timeout=30, input_text=None):
    return adb_command(["-P", str(ensure_network_adb())] + args, timeout, input_text)


def parse_devices(text):
    usb, wireless = [], []
    for line in text.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 2 or parts[1] not in ("device", "unauthorized", "offline") or parts[0].startswith("emulator-"):
            continue
        metadata = dict(p.split(":", 1) for p in parts[2:] if ":" in p)
        wifi = "usb" not in metadata and (":" in parts[0] or "._adb-tls-connect._tcp" in parts[0])
        device = {"id": parts[0], "status": parts[1], "transport": "wifi" if wifi else "usb",
                  "name": metadata.get("model", "Android 手机").replace("_", " ")}
        (wireless if wifi else usb).append(device)
    return usb, wireless


def lan_endpoint(value):
    # Literal LAN IPv4 + port only, so user input never becomes an ADB option or shell command.
    match = re.fullmatch(r"\s*(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})\s*", str(value))
    if not match:
        raise ValueError("请输入手机显示的 IP:端口，例如 192.168.1.8:37123")
    ip = ipaddress.ip_address(match[1])
    port = int(match[2])
    if not (ip.is_private and not ip.is_unspecified and not ip.is_multicast) or not 1024 <= port <= 65535:
        raise ValueError("请使用局域网 IP 和有效端口")
    return str(ip) + ":" + str(port)


def parse_mdns(text):
    services = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) != 3:
            continue
        name, service_type, endpoint = parts
        service_type = service_type.rstrip(".")
        if service_type not in ("_adb-tls-pairing._tcp", "_adb-tls-connect._tcp"):
            continue
        try:
            endpoint = lan_endpoint(endpoint)
        except ValueError:
            continue
        services.append({"id": name, "kind": "pair" if service_type == "_adb-tls-pairing._tcp" else "connect", "endpoint": endpoint})
    return services


def update_bonjour(data):
    global BONJOUR_SERVICES, BONJOUR_UPDATED
    services = data.get("services", [])
    if not isinstance(services, list) or len(services) > 100:
        raise ValueError("发现服务数量无效")
    sanitized = []
    for service in services:
        name = str(service["id"])
        kind = service["kind"]
        if kind not in ("pair", "connect") or not name or len(name) > 255 or any(ord(c) < 32 for c in name):
            raise ValueError("发现服务无效")
        sanitized.append({"id": name, "kind": kind, "endpoint": lan_endpoint(service["endpoint"])})
    with LOCK:
        BONJOUR_SERVICES, BONJOUR_UPDATED = sanitized, time.time()
    return {"ok": True}


def start_pair_qr(_):
    global PAIR, RECONNECT_SUSPENDED
    ensure_network_adb()
    with LOCK:
        RECONNECT_SUSPENDED = False
        if PAIR["status"] == "pairing":
            raise ValueError("正在配对，请稍候")
        name = "studio-" + secrets.token_hex(5)
        password = secrets.token_hex(10)
        PAIR = {"status": "waiting", "detail": "用手机“无线调试 → 使用二维码配对”扫描此码", "name": name,
                "password": password, "qr": "WIFI:T:ADB;S:" + name + ";P:" + password + ";;", "expiresAt": time.time() + 180}
    return {"ok": True}


def pair_device(endpoint, code, qr_name=None):
    global PAIR
    with LOCK:
        if qr_name is not None and (PAIR.get("name") != qr_name or PAIR["status"] != "waiting"):
            return
        PAIR = {"status": "pairing", "detail": "正在与手机配对…"}
    try:
        # Feed the one-time secret on stdin; never expose it in process arguments or logs.
        output = network_adb(["pair", endpoint], timeout=25, input_text=code + "\n").decode("utf-8", "replace")
        if "successfully paired" not in output.lower():
            raise ValueError("配对未完成，请重新打开手机上的配对页面后重试")
    except Exception:
        with LOCK:
            PAIR = {"status": "error", "detail": "配对未完成。请保持手机配对页面打开，检查同一 Wi-Fi 后重试；也可以使用配对码。"}
        return
    with LOCK:
        PAIR = {"status": "paired", "detail": "配对成功，正在等待手机连接…"}
        candidates = [s for s in WIRELESS_SERVICES if s["kind"] == "connect" and s["endpoint"].split(":")[0] == endpoint.split(":")[0]]
    if len(candidates) == 1:
        try:
            network_adb(["connect", candidates[0]["endpoint"]], timeout=12)
        except Exception:
            with LOCK:
                PAIR = {"status": "paired", "detail": "已配对，暂未连接。可在下方输入无线调试主页的连接地址。"}


def pair_with_code(data):
    global RECONNECT_SUSPENDED
    endpoint = lan_endpoint(data.get("endpoint", ""))
    code = str(data.get("code", "")).strip()
    if not re.fullmatch(r"[0-9]{6}", code):
        raise ValueError("请输入手机显示的 6 位配对码")
    with LOCK:
        RECONNECT_SUSPENDED = False
        if PAIR["status"] == "pairing":
            raise ValueError("正在配对，请稍候")
        PAIR["status"] = "pairing"
    threading.Thread(target=pair_device, args=(endpoint, code), daemon=True).start()
    return {"ok": True}


def connect_wireless(data):
    global RECONNECT_SUSPENDED
    endpoint = lan_endpoint(data.get("endpoint", ""))
    RECONNECT_SUSPENDED = False
    def work(job):
        global PAIR
        job["detail"] = "正在连接手机…"
        with LOCK:
            PAIR = {"status": "connecting", "detail": "正在连接手机的无线调试端口…"}
        try:
            text = network_adb(["connect", endpoint], timeout=15).decode("utf-8", "replace")
            if not any(s in text.lower() for s in ("connected to", "already connected")):
                raise ValueError(text)
        except Exception as error:
            reason = str(error).lower()
            if "connection refused" in reason:
                detail = "手机端口拒绝连接。请关闭再开启手机“无线调试”，使用主页的新端口；已配对的设备不用重复扫码。"
            elif "no route to host" in reason or "network is unreachable" in reason:
                detail = "Mac 暂时无法访问手机地址。请检查同一 Wi-Fi 和 LinkDesk 的本地网络许可。"
            elif "authenticate" in reason or "pair" in reason:
                detail = "手机尚未授权这台电脑。请使用无线调试中的二维码或配对码完成配对。"
            else:
                detail = "连接未完成，请检查手机无线调试是否开启，以及主页的连接地址是否已变化。"
            with LOCK:
                PAIR = {"status": "error", "detail": detail}
            raise ValueError(PAIR["detail"])
        with LOCK:
            PAIR = {"status": "paired", "detail": "正在确认手机连接…"}
        return "已连接手机；可无线投屏和传文件"
    return new_job("连接手机 · Wi-Fi", work, kind="connection")


def wechat_scan(data):
    import importlib.util
    serial = str(data.get("device", ""))
    image = Path(data["path"]).resolve(strict=True)
    if not image.is_file() or not 8 <= image.stat().st_size <= 16 * 1024 * 1024:
        raise ValueError("请选择有效的二维码截图（不超过 16 MB）")
    with image.open("rb") as stream:
        if stream.read(8) != b"\x89PNG\r\n\x1a\n":
            raise ValueError("微信识别需要 PNG 截图")
    adb(serial, ["get-state"])
    with LOCK:
        if serial in WECHAT_RUNNING:
            raise ValueError("正在为这台手机打开微信，请稍候")
        WECHAT_RUNNING.add(serial)
    try:
        spec = importlib.util.spec_from_file_location("linkdesk_wechat", Path(__file__).with_name("wechat.py"))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
    except Exception:
        with LOCK:
            WECHAT_RUNNING.discard(serial)
        raise
    def work(job):
        try:
            handoff = module.Handoff(adb, start_mirror, serial, job)
            with LOCK:
                WECHAT_IMAGES.add((serial, handoff.remote, handoff.directory))
            return handoff.run(image)
        finally:
            with LOCK:
                WECHAT_RUNNING.discard(serial)
    return new_job("交给手机微信识别", work, kind="handoff")


def disconnect_wireless(data):
    global RECONNECT_SUSPENDED, PAIR
    serial = str(data.get("device", ""))
    with LOCK:
        if not any(d["id"] == serial for d in WIRELESS):
            raise ValueError("这台无线手机已断开")
    device = next(d for d in WIRELESS if d["id"] == serial)
    RECONNECT_SUSPENDED = True
    with LOCK:
        PAIR = {"status": "idle", "detail": "已断开 Wi-Fi；点击刷新连接码可重新连接"}
    prefix = ["-P", str(device["adbPort"])] if device.get("adbPort") else []
    adb_command(prefix + ["disconnect", serial], timeout=10)
    return {"ok": True}


def poll_usb():
    global USB, WIRELESS, WIRELESS_SERVICES, USB_ERROR, PAIR
    while not STOP.is_set():
        try:
            r = subprocess.run([str(TOOLS / "adb"), "devices", "-l"], capture_output=True, timeout=8)
            if r.returncode:
                raise RuntimeError(r.stderr.decode("utf-8", "replace")[-400:])
            usb, wireless = parse_devices(r.stdout.decode("utf-8", "replace"))
            if NETWORK_ADB_PORT is not None:
                network_devices = adb_command(["-P", str(NETWORK_ADB_PORT), "devices", "-l"], timeout=6)
                _, owned_wireless = parse_devices(network_devices.decode("utf-8", "replace"))
                for device in owned_wireless:
                    device["adbPort"] = NETWORK_ADB_PORT
                merged_devices = {d["id"]: d for d in wireless}
                merged_devices.update({d["id"]: d for d in owned_wireless})
                wireless = list(merged_devices.values())
            with LOCK:
                USB, WIRELESS, USB_ERROR = usb, wireless, ""
                if any(d["status"] == "device" for d in wireless) and PAIR["status"] in ("paired", "idle", "waiting"):
                    PAIR = {"status": "connected", "detail": "Wi-Fi 已连接，可以拔掉数据线"}
                elif not wireless and PAIR["status"] == "connected":
                    PAIR = {"status": "idle", "detail": "无线连接已断开，请刷新连接码或重新连接"}
            prefix = ["-P", str(NETWORK_ADB_PORT)] if NETWORK_ADB_PORT else []
            mdns = adb_command(prefix + ["mdns", "services"], timeout=5)
            services = parse_mdns(mdns.decode("utf-8", "replace"))
            with LOCK:
                merged = {(s["id"], s["kind"]): s for s in services}
                merged.update({(s["id"], s["kind"]): s for s in MDNS_SERVICES})
                services = list(merged.values())
                if time.time() - BONJOUR_UPDATED < 45:
                    merged = {(s["id"], s["kind"]): s for s in services}
                    merged.update({(s["id"], s["kind"]): s for s in BONJOUR_SERVICES})
                    services = list(merged.values())
                WIRELESS_SERVICES = services
                verified = {s["id"] for s in services if s["kind"] == "connect" and any(
                    d["status"] == "device" and (d["id"] == s["endpoint"] or d["id"].startswith(s["id"] + "._adb-tls-connect._tcp")) for d in wireless)}
                if not verified.issubset(TRUSTED_WIRELESS):
                    TRUSTED_WIRELESS.update(verified)
                    (ROOT / "wireless-trusted.json").write_text(json.dumps(sorted(TRUSTED_WIRELESS)[-30:]))
                if PAIR.get("expiresAt", float("inf")) < time.time():
                    PAIR = {"status": "expired", "detail": "连接码已过期，点击刷新生成新码"}
                qr_name, password = PAIR.get("name"), PAIR.get("password")
                match = next((s for s in services if s["kind"] == "pair" and s["id"] == qr_name), None) if PAIR["status"] == "waiting" else None
            if match:
                pair_device(match["endpoint"], password, qr_name)
            elif NETWORK_ADB_PORT and not RECONNECT_SUSPENDED and not wireless and PAIR["status"] != "pairing":
                for candidate in services:
                    if candidate["kind"] == "connect" and candidate["id"] in TRUSTED_WIRELESS and RECONNECT_AFTER.get(candidate["id"], 0) < time.time():
                        RECONNECT_AFTER[candidate["id"]] = time.time() + 15
                        try:
                            network_adb(["connect", candidate["endpoint"]], timeout=8)
                        except Exception:
                            pass
                        break
        except Exception as e:
            with LOCK:
                USB_ERROR = str(e)
        STOP.wait(2)


def transfer_progress(job, done, total):
    elapsed = max(0.05, time.monotonic() - job.setdefault("_clock", time.monotonic()))
    job.update(bytesDone=max(0, int(done)), bytesTotal=max(0, int(total)), rate=max(0, done / elapsed),
               progress=min(0.99, done / total) if total > 0 else 0)


def adb_transfer(serial, arguments, job, offset, file_size, total):
    device = next((d for d in USB + WIRELESS if d["id"] == serial and d["status"] == "device"), None)
    if not device:
        raise ValueError("手机已断开，请重新连接后重试")
    prefix = ["-P", str(device["adbPort"])] if device.get("adbPort") else []
    master, slave = pty.openpty()
    process = None
    transcript = ""
    try:
        # ADB emits byte-copy progress only when its output is a terminal.
        process = subprocess.Popen([str(TOOLS / "adb")] + prefix + ["-s", serial] + arguments,
                                   stdin=subprocess.DEVNULL, stdout=slave, stderr=slave)
        os.close(slave)
        slave = -1
        with LOCK:
            CHILDREN.add(process)
        deadline = time.monotonic() + 1800
        while True:
            if time.monotonic() > deadline:
                process.kill()
                raise ValueError("传输超时，请检查数据线或 Wi-Fi 后重试")
            readable, _, _ = select.select([master], [], [], 0.2)
            if readable:
                try:
                    block = os.read(master, 65536)
                except OSError:
                    break
                if not block:
                    break
                transcript = (transcript + block.decode("utf-8", "replace"))[-12000:]
                percentages = re.findall(r"\[\s*([0-9]{1,3})%\]", transcript)
                if percentages:
                    done = offset + file_size * min(100, int(percentages[-1])) / 100
                    transfer_progress(job, done, total)
            elif process.poll() is not None:
                break
        process.wait(timeout=5)
        if process.returncode:
            error = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", transcript).strip()[-500:]
            raise RuntimeError(error or "文件传输失败，请检查手机连接")
        transfer_progress(job, offset + file_size, total)
    finally:
        if slave >= 0:
            os.close(slave)
        os.close(master)
        if process is not None:
            if process.poll() is None:
                process.kill()
                process.wait()
            with LOCK:
                CHILDREN.discard(process)


def new_job(title, work, kind="transfer"):
    job = {"id": secrets.token_hex(8), "title": title, "detail": "准备中…", "status": "running", "progress": 0.0,
           "kind": kind, "bytesDone": 0, "bytesTotal": 0, "rate": 0, "startedAt": time.time(), "retryable": kind == "transfer"}
    with LOCK:
        JOBS.insert(0, job)
        if kind == "transfer":
            RETRIES[job["id"]] = (title, work)
        for expired in JOBS[30:]:
            RETRIES.pop(expired["id"], None)
        del JOBS[30:]

    def run():
        try:
            detail = work(job)
            job.update(status="done", progress=1.0, bytesDone=job["bytesTotal"], finishedAt=time.time(), detail=detail or "已完成")
        except Exception as e:
            job.update(status="error", finishedAt=time.time(), detail=str(e)[:600])
    threading.Thread(target=run, daemon=True).start()
    return {"job": job["id"]}


def retry_transfer(data):
    with LOCK:
        job = next((j for j in JOBS if j["id"] == data.get("id")), None)
        retry = RETRIES.get(data.get("id"))
        if not job or job["status"] != "error" or not retry:
            raise ValueError("此传输无法重试，请重新选择文件发送")
    return new_job(*retry)


def clear_finished(_):
    with LOCK:
        for job in list(JOBS):
            if job.get("kind") == "transfer" and job["status"] != "running":
                JOBS.remove(job)
                RETRIES.pop(job["id"], None)
    return {"ok": True}


def list_phone(serial, path):
    path = phone_path(path)
    script = ('for p in ' + shlex.quote(path) + '/*; do [ -e "$p" ] || continue; '
              'if [ -d "$p" ]; then printf "D\\000%s\\000" "$p"; '
              'else printf "F\\000%s\\000" "$p"; fi; done')
    raw = adb(serial, ["exec-out", "sh", "-c", script])
    if raw.startswith(b"sh:") or b"inaccessible or not found" in raw:
        raise RuntimeError("无法读取手机文件夹，请确认手机已解锁")
    fields = raw.decode("utf-8", "replace").split("\0")
    files = []
    for i in range(0, len(fields) - 1, 2):
        if fields[i] in ("D", "F") and fields[i+1]:
            p = fields[i+1]
            files.append({"id": p, "name": p.rsplit("/", 1)[-1], "directory": fields[i] == "D"})
    return {"files": sorted(files, key=lambda f: (not f["directory"], f["name"].lower()))[:1000]}


def send_usb(data):
    serial = data["device"]
    paths = [Path(p).expanduser().resolve(strict=True) for p in data.get("paths", [])]
    if not paths or len(paths) > 100 or any(not p.is_file() for p in paths):
        raise ValueError("请选择 1–100 个文件")

    def work(job):
        total = sum(p.stat().st_size for p in paths)
        job["_clock"] = time.monotonic()
        transfer_progress(job, 0, total)
        completed = 0
        for i, p in enumerate(paths):
            name = safe_name(p.name)
            # Unique suffix prevents overwriting an existing phone file.
            remote = "/sdcard/Download/" + Path(name).stem + "_" + time.strftime("%m%d_%H%M%S") + "_" + secrets.token_hex(2) + Path(name).suffix
            job.update(detail="正在发送 " + name, progress=completed / max(total, 1))
            size = p.stat().st_size
            adb_transfer(serial, ["push", str(p), remote], job, completed, size, total)
            completed += size
            # Let gallery / Downloads index the newly received file.
            try:
                adb(serial, ["shell", "am", "broadcast", "-a", "android.intent.action.MEDIA_SCANNER_SCAN_FILE", "-d", shlex.quote("file://" + remote)], timeout=15)
            except Exception:
                pass  # The file was copied; media indexing is optional.
        return "已发送到手机的 Download 文件夹"
    transport = "Wi-Fi" if any(d["id"] == serial for d in WIRELESS) else "USB"
    return new_job("发送到手机 · " + transport, work)


def pull_usb(data):
    serial, remote = data["device"], phone_path(data["path"])
    dest = Path(data["destination"]).expanduser()
    if not dest.is_dir():
        raise ValueError("请选择有效的 Mac 保存文件夹")

    def work(job):
        name = safe_name(remote.rsplit("/", 1)[-1])
        staging = dest / (".linkdesk-" + secrets.token_hex(12) + ".partial")
        with LOCK:
            STAGING.add(staging)
        try:
            job["detail"] = "正在接收 " + name
            try:
                size = int(adb(serial, ["exec-out", "stat", "-c", "%s", remote], timeout=10).strip())
            except Exception:
                size = 0
            job["_clock"] = time.monotonic()
            transfer_progress(job, 0, size)
            adb_transfer(serial, ["pull", remote, str(staging)], job, 0, size, size)
            target = publish_unique(staging, dest, name)
            job["savedPaths"] = [str(target)]
            return "已保存：" + str(target)
        finally:
            staging.unlink(missing_ok=True)
            with LOCK:
                STAGING.discard(staging)
    transport = "Wi-Fi" if any(d["id"] == serial for d in WIRELESS) else "USB"
    return new_job("保存到 Mac · " + transport, work)


def navigate_phone(data):
    action = str(data.get("action", ""))
    keys = {"back": (4, "已返回"), "home": (3, "已回到主页"), "recent": (187, "已打开最近任务")}
    if action not in keys:
        raise ValueError("不支持的手机导航操作")
    key, message = keys[action]
    adb(str(data.get("device", "")), ["shell", "input", "keyevent", str(key)], timeout=8)
    return {"ok": True, "action": action, "message": message}


def write_mirror_control(path, command):
    staging = path.with_name(path.name + ".tmp")
    try:
        with open(staging, "w", opener=lambda p, flags: os.open(p, flags, 0o600)) as stream:
            json.dump(command, stream)
        os.replace(staging, path)
    finally:
        staging.unlink(missing_ok=True)


def mirror_pin_acknowledgement(control, process, request):
    try:
        state = json.loads(Path(str(control["path"]) + ".state").read_text())
    except (OSError, ValueError):
        return None
    if not isinstance(state, dict) or state.get("request") != request or state.get("pid") != process.pid:
        return None
    pinned = state.get("pinned")
    if isinstance(pinned, bool):
        return pinned
    # Mirrors already running during an upgrade may still have the old native
    # bridge loaded. Only its exact 0/1 wire values are accepted and normalized.
    if type(pinned) is int and pinned in (0, 1):
        return bool(pinned)
    return None


def set_mirror_pinned(data):
    serial = str(data.get("device", ""))
    pinned = data.get("pinned")
    if not isinstance(pinned, bool):
        raise ValueError("置顶状态无效")
    with LOCK:
        process = MIRRORS.get(serial)
        control = MIRROR_CONTROLS.get(serial)
        if not process or process.poll() is not None:
            raise ValueError("投屏窗口已关闭，请先打开投屏")
        if not control:
            raise ValueError("当前投屏不支持置顶切换，请更新后重新打开投屏")
        request = secrets.token_hex(16)
        control["request"] = request
        write_mirror_control(control["path"], {"request": request, "pinned": pinned})
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        with LOCK:
            if MIRRORS.get(serial) is not process or process.poll() is not None:
                raise ValueError("投屏窗口已关闭")
            if mirror_pin_acknowledgement(control, process, request) is pinned:
                control["pinned"] = pinned
                return {"ok": True, "pinned": pinned}
        time.sleep(0.05)
    raise ValueError("投屏窗口暂未响应置顶切换，请稍后重试")


def mirror_session(serial, process):
    control = MIRROR_CONTROLS.get(serial)
    if control:
        pinned = mirror_pin_acknowledgement(control, process, control.get("request"))
        if pinned is not None:
            control["pinned"] = pinned
    return {"id": serial, "pid": process.pid, "pinned": control.get("pinned", False) if control else False}


def start_mirror(data):
    serial = data["device"]
    adb(serial, ["get-state"])
    if serial in MIRRORS and MIRRORS[serial].poll() is None:
        return {"ok": True, "message": "投屏已经打开，请查看手机窗口"}
    env = dict(os.environ, ADB=str(TOOLS / "adb"), SCRCPY_SERVER_PATH=str(TOOLS / "scrcpy-server"))
    device = next(d for d in USB + WIRELESS if d["id"] == serial)
    if device.get("adbPort"):
        env["ADB_SERVER_SOCKET"] = "tcp:localhost:" + str(device["adbPort"])
    log = open(ROOT / "mirror.log", "wb")
    bundled = TOOLS / "LinkDesk Mirror.app/Contents/MacOS/scrcpy"
    executable = bundled if bundled.is_file() else TOOLS / "scrcpy"
    control = None
    library = TOOLS / "LinkDesk Mirror.app/Contents/Frameworks/LinkDeskMirror.dylib"
    if library.is_file():
        directory = ROOT / "mirror-controls"
        directory.mkdir(mode=0o700, exist_ok=True)
        path = directory / (secrets.token_hex(16) + ".json")
        request = secrets.token_hex(16)
        write_mirror_control(path, {"request": request, "pinned": False})
        control = {"path": path, "pinned": False, "request": request}
        env["DYLD_INSERT_LIBRARIES"] = str(library)
        env["LINKDESK_MIRROR_CONTROL"] = str(path)
    args = [str(executable), "-s", serial, "--window-title=LinkDesk · Android",
            "--window-height=740", "--max-size=1600", "--max-fps=45", "--no-audio"]
    try:
        p = subprocess.Popen(args, env=env, stdout=log, stderr=log)
    except Exception:
        if control:
            control["path"].unlink(missing_ok=True)
        raise
    finally:
        log.close()
    with LOCK:
        MIRRORS[serial] = p
        if control:
            MIRROR_CONTROLS[serial] = control

    def monitor():
        code = p.wait()
        if control:
            with LOCK:
                if MIRROR_CONTROLS.get(serial) is control:
                    MIRROR_CONTROLS.pop(serial, None)
            control["path"].unlink(missing_ok=True)
            Path(str(control["path"]) + ".state").unlink(missing_ok=True)
        if code and not STOP.is_set():
            detail = (ROOT / "mirror.log").read_text(errors="replace")[-700:]
            with LOCK:
                JOBS.insert(0, {"id": secrets.token_hex(8), "title": "投屏未能保持连接", "status": "error", "progress": 0, "detail": detail})
    threading.Thread(target=monitor, daemon=True).start()
    return {"ok": True}


def publish_unique(staging, directory, name):
    """Atomic, no overwrite, and no following symlink destinations."""
    for i in range(10000):
        target = directory / (name if i == 0 else Path(name).stem + " (" + str(i) + ")" + Path(name).suffix)
        try:
            os.link(staging, target)
            staging.unlink()
            return target
        except FileExistsError:
            continue
    raise ValueError("同名文件过多，请更换保存目录")


def make_identity():
    global INFO, CERT
    ROOT.mkdir(parents=True, exist_ok=True, mode=0o700)
    cert, key = ROOT / "certificate.pem", ROOT / "private-key.pem"
    if not cert.exists() or not key.exists():
        subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650",
                        "-keyout", str(key), "-out", str(cert), "-subj", "/CN=LinkDesk"],
                       check=True, capture_output=True)
        key.chmod(0o600)
    pem = cert.read_text()
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
    INFO = {"alias": "LinkDesk · " + socket.gethostname().split(".")[0], "version": VERSION,
            "deviceModel": "Mac", "deviceType": "desktop", "fingerprint": fingerprint,
            "port": LAN_PORT, "protocol": "https", "download": False}
    CERT = (str(cert), str(key))


def valid_peer(info, ip):
    address = ipaddress.ip_address(ip)
    if not (address.is_private or address.is_link_local or address.is_loopback):
        raise ValueError("仅支持局域网设备")
    fingerprint = str(info.get("fingerprint", ""))
    if len(fingerprint) != 64 or any(c not in "0123456789abcdefABCDEF" for c in fingerprint):
        raise ValueError("设备证书指纹无效")
    port = int(info.get("port", LAN_PORT))
    if port < 1024 or port > 65535 or info.get("protocol", "https") != "https":
        raise ValueError("仅支持加密的 LocalSend v2 连接")
    return {"id": fingerprint.lower(), "name": str(info.get("alias", "LocalSend 设备"))[:100],
            "ip": ip, "port": port, "lastSeen": time.time(), "model": str(info.get("deviceModel", ""))[:100]}


def remember(info, ip):
    peer = valid_peer(info, ip)
    if peer["id"] != INFO["fingerprint"]:
        with LOCK:
            PEERS[peer["id"]] = peer
    return peer


def peer_connection(peer, timeout=15):
    # Discovery supplies the LocalSend self-signed certificate fingerprint.
    # Pin the actual certificate before sending file metadata or bytes.
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.load_cert_chain(*CERT)
    conn = http.client.HTTPSConnection(peer["ip"], peer["port"], context=context, timeout=timeout)
    conn.connect()
    actual = hashlib.sha256(conn.sock.getpeercert(binary_form=True)).hexdigest()
    if not secrets.compare_digest(actual.lower(), peer["id"].lower()):
        conn.close()
        raise ValueError("设备证书已变化，请重新发现设备")
    return conn


def register_peer(info, ip):
    try:
        peer = remember(info, ip)
        if peer["id"] == INFO["fingerprint"]:
            return
        c = peer_connection(peer, 4)
        c.request("POST", "/api/localsend/v2/register", json.dumps(INFO), {"Content-Type": "application/json"})
        response = c.getresponse()
        payload = response.read(65536)
        if response.status == 200:
            remember(json.loads(payload), ip)
        c.close()
    except Exception:
        pass  # Discovery failures are expected when devices leave the network.


def announce(sock):
    payload = json.dumps(dict(INFO, announce=True)).encode()
    sock.sendto(payload, (GROUP, LAN_PORT))


def discovery():
    global LAN_ERROR
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        if hasattr(socket, "SO_REUSEPORT"):
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        sock.bind(("", LAN_PORT))
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, struct.pack("4s4s", socket.inet_aton(GROUP), socket.inet_aton("0.0.0.0")))
        sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
        sock.settimeout(1)
        last = 0
        while not STOP.is_set():
            if time.time() - last > 12:
                announce(sock)
                last = time.time()
            try:
                payload, addr = sock.recvfrom(65536)
                info = json.loads(payload)
                peer = remember(info, addr[0])
                if info.get("announce") and peer["id"] != INFO["fingerprint"]:
                    threading.Thread(target=register_peer, args=(info, addr[0]), daemon=True).start()
            except (socket.timeout, ValueError, KeyError, TypeError):
                pass
    except Exception as e:
        LAN_ERROR = "自动发现暂不可用：" + str(e)
    finally:
        sock.close()


def send_lan(data):
    with LOCK:
        peer = dict(PEERS[data["peer"]])
    paths = [Path(p).resolve(strict=True) for p in data["paths"]]
    if not paths or len(paths) > 100 or any(not p.is_file() for p in paths):
        raise ValueError("请选择 1–100 个文件")

    def work(job):
        files, mapping = {}, {}
        for p in paths:
            fid = secrets.token_hex(8)
            files[fid] = {"id": fid, "fileName": safe_name(p.name), "size": p.stat().st_size,
                          "fileType": mimetypes.guess_type(p.name)[0] or "application/octet-stream"}
            mapping[fid] = p
        job["detail"] = "等待 " + peer["name"] + " 接收…"
        c = peer_connection(peer, 100)
        try:
            c.request("POST", "/api/localsend/v2/prepare-upload", json.dumps({"info": INFO, "files": files}), {"Content-Type": "application/json"})
            r = c.getresponse()
            raw = r.read(65536)
            if r.status != 200:
                raise ValueError({403: "对方拒绝了文件", 409: "对方正在接收其他文件", 401: "对方启用了 PIN，请暂用 USB 传输"}.get(r.status, "对方未接受传输（" + str(r.status) + "）"))
            session = json.loads(raw)
        finally:
            c.close()
        total = sum(p.stat().st_size for p in paths) or 1
        job["_clock"] = time.monotonic()
        transfer_progress(job, 0, total)
        sent, accepted = 0, 0
        for fid, token in session.get("files", {}).items():
            if fid not in mapping:
                continue
            p = mapping[fid]
            job["detail"] = "正在发送 " + p.name
            c = peer_connection(peer, 60)
            try:
                query = urllib.parse.urlencode({"sessionId": session["sessionId"], "fileId": fid, "token": token})
                c.putrequest("POST", "/api/localsend/v2/upload?" + query)
                c.putheader("Content-Length", str(p.stat().st_size))
                c.putheader("Content-Type", "application/octet-stream")
                c.endheaders()
                with p.open("rb") as stream:
                    while True:
                        block = stream.read(256 * 1024)
                        if not block:
                            break
                        c.send(block)
                        sent += len(block)
                        transfer_progress(job, sent, total)
                response = c.getresponse()
                response.read(65536)
                if response.status != 200:
                    raise ValueError("发送失败（" + str(response.status) + "）")
                accepted += 1
            finally:
                c.close()
        if not accepted:
            raise ValueError("对方没有选择接收文件")
        return "已发送 " + str(accepted) + " 个文件给 " + peer["name"]
    return new_job("发送到手机 · Wi-Fi", work)


class QuietServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "LinkDesk"

    def log_message(self, *args):
        pass  # Never log URLs containing transfer tokens.

    def reply(self, code, data=None):
        body = json.dumps(data if data is not None else {}).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.close_connection = True

    def body(self):
        size = int(self.headers.get("Content-Length", "0"))
        if size <= 0 or size > 1024 * 1024:
            raise ValueError("请求大小无效")
        self.connection.settimeout(15)
        return json.loads(self.rfile.read(size))

    def authorized(self):
        return not self.headers.get("Origin") and secrets.compare_digest(self.headers.get("Authorization", ""), "Bearer " + TOKEN)

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path)
        if self.server.is_control:
            if not self.authorized():
                return self.reply(403)
            if path.path == "/state":
                with LOCK:
                    state = {"usb": list(USB), "wireless": list(WIRELESS), "wirelessServices": list(WIRELESS_SERVICES),
                             "pairing": {k: v for k, v in PAIR.items() if k in ("status", "detail", "qr", "expiresAt")},
                             "usbError": USB_ERROR, "peers": [p for p in PEERS.values() if time.time() - p["lastSeen"] < 60],
                             "offers": [{k: v for k, v in o.items() if k in ("id", "name", "files", "size")} for o in OFFERS.values() if not o["event"].is_set()],
                             "jobs": [{k: v for k, v in j.items() if not k.startswith("_")} for j in JOBS], "alias": INFO.get("alias", "LinkDesk"), "lanReady": LAN_READY, "lanError": LAN_ERROR,
                             "mirroring": [k for k, p in MIRRORS.items() if p.poll() is None],
                             "mirrorSessions": [mirror_session(k, p) for k, p in MIRRORS.items() if p.poll() is None],
                             "downloadDirectory": str(DOWNLOADS)}
                return self.reply(200, state)
            if path.path == "/phone-files":
                try:
                    q = urllib.parse.parse_qs(path.query)
                    return self.reply(200, list_phone(q["device"][0], q["path"][0]))
                except Exception as e:
                    return self.reply(400, {"error": str(e)})
        elif path.path == "/api/localsend/v2/info":
            return self.reply(200, INFO)
        self.reply(404)

    def do_POST(self):
        path = urllib.parse.urlsplit(self.path)
        try:
            if self.server.is_control:
                if not self.authorized():
                    return self.reply(403)
                data = self.body()
                routes = {"/send-usb": send_usb, "/pull-usb": pull_usb, "/mirror": start_mirror, "/send-lan": send_lan,
                          "/navigate": navigate_phone, "/mirror/pin": set_mirror_pinned,
                          "/wireless/qr": start_pair_qr, "/wireless/pair": pair_with_code,
                          "/wireless/connect": connect_wireless, "/wireless/disconnect": disconnect_wireless,
                          "/wireless/discovery": update_bonjour, "/jobs/retry": retry_transfer, "/jobs/clear": clear_finished,
                          "/wechat/scan": wechat_scan}
                if path.path in routes:
                    return self.reply(200, routes[path.path](data))
                if path.path == "/offer":
                    with LOCK:
                        offer = OFFERS.get(data["id"])
                        if not offer:
                            raise ValueError("接收请求已过期")
                        offer["accepted"] = data.get("accept") is True
                        offer["event"].set()
                    return self.reply(200)
                return self.reply(404)
            if path.path == "/api/localsend/v2/register":
                remember(self.body(), self.client_address[0])
                return self.reply(200, INFO)
            if path.path == "/api/localsend/v2/prepare-upload":
                return self.prepare(self.body())
            if path.path == "/api/localsend/v2/upload":
                return self.upload(urllib.parse.parse_qs(path.query))
            if path.path == "/api/localsend/v2/cancel":
                q = urllib.parse.parse_qs(path.query)
                with LOCK:
                    session = SESSIONS.get(q.get("sessionId", [""])[0])
                    if session and session["ip"] == self.client_address[0]:
                        session["cancelled"] = True
                return self.reply(200)
            self.reply(404)
        except (ValueError, KeyError, TypeError, OSError, RuntimeError, subprocess.SubprocessError) as e:
            self.reply(400, {"error": str(e)[:600]})

    def prepare(self, data):
        peer = remember(data["info"], self.client_address[0])
        files = data.get("files", {})
        if not isinstance(files, dict) or not 1 <= len(files) <= 100:
            raise ValueError("一次最多接收 100 个文件")
        total = 0
        for fid, meta in files.items():
            safe_name(meta["fileName"])
            size = meta.get("size")
            if type(size) is not int or size < 0 or len(str(fid)) > 200:
                raise ValueError("文件大小无效")
            total += size
        DOWNLOADS.mkdir(parents=True, exist_ok=True)
        if total + 256 * 1024 * 1024 > shutil.disk_usage(DOWNLOADS).free:
            return self.reply(400, {"error": "Mac 剩余空间不足"})
        with LOCK:
            # Expire stale sessions and bound memory / simultaneous consent prompts.
            for sid in list(SESSIONS):
                if time.time() - SESSIONS[sid]["created"] > 1800:
                    del SESSIONS[sid]
            if any(not o["event"].is_set() for o in OFFERS.values()) or len(SESSIONS) >= 8:
                return self.reply(409)
            oid = secrets.token_hex(16)
            offer = {"id": oid, "name": peer["name"], "files": [safe_name(f["fileName"]) for f in files.values()],
                     "size": total, "event": threading.Event(), "accepted": False}
            OFFERS[oid] = offer
        offer["event"].wait(90)
        with LOCK:
            OFFERS.pop(oid, None)
            if not offer["accepted"]:
                return self.reply(403)
            sid = secrets.token_hex(24)
            tokens = {fid: secrets.token_hex(24) for fid in files}
            SESSIONS[sid] = {"ip": self.client_address[0], "created": time.time(), "files": files, "tokens": tokens,
                             "active": set(), "done": set(), "cancelled": False}
        self.reply(200, {"sessionId": sid, "files": tokens})

    def upload(self, q):
        sid, fid, token = (q.get(k, [""])[0] for k in ("sessionId", "fileId", "token"))
        with LOCK:
            session = SESSIONS.get(sid)
            if not session or session["ip"] != self.client_address[0] or session["cancelled"] or time.time() - session["created"] > 1800:
                return self.reply(403)
            if fid not in session["tokens"] or not secrets.compare_digest(token, session["tokens"][fid]):
                return self.reply(403)
            if fid in session["done"] or fid in session["active"]:
                return self.reply(409)
            meta = session["files"][fid]
            size = int(self.headers.get("Content-Length", "-1"))
            if size != meta["size"] or self.headers.get("Transfer-Encoding"):
                return self.reply(400)
            session["active"].add(fid)
        name = safe_name(meta["fileName"])
        staging = DOWNLOADS / (".linkdesk-" + secrets.token_hex(16) + ".partial")
        with LOCK:
            STAGING.add(staging)
        job = {"id": secrets.token_hex(8), "title": "接收文件 · Wi-Fi", "detail": name, "status": "running", "progress": 0,
               "kind": "transfer", "retryable": False, "bytesDone": 0, "bytesTotal": size, "rate": 0, "_clock": time.monotonic()}
        with LOCK:
            JOBS.insert(0, job)
            del JOBS[30:]
        try:
            self.connection.settimeout(45)
            digest = hashlib.sha256()
            remaining = size
            with staging.open("xb") as stream:
                while remaining:
                    if session["cancelled"]:
                        raise ValueError("传输已取消")
                    block = self.rfile.read(min(256 * 1024, remaining))
                    if not block:
                        raise ValueError("连接中断，文件未保存")
                    stream.write(block)
                    digest.update(block)
                    remaining -= len(block)
                    transfer_progress(job, size - remaining, size)
            if meta.get("sha256") and not secrets.compare_digest(digest.hexdigest(), str(meta["sha256"]).lower()):
                job.update(status="error", detail="文件校验失败，未保存")
                return self.reply(422)
            target = publish_unique(staging, DOWNLOADS, name)
            with LOCK:
                session["done"].add(fid)
                if len(session["done"]) == len(session["files"]):
                    SESSIONS.pop(sid, None)
            job.update(status="done", progress=1.0, bytesDone=size, savedPaths=[str(target)], detail="已保存：" + str(target))
            self.reply(200)
        except Exception as e:
            job.update(status="error", detail=str(e)[:300])
            self.reply(400, {"error": str(e)[:300]})
        finally:
            staging.unlink(missing_ok=True)
            with LOCK:
                STAGING.discard(staging)
                session["active"].discard(fid)


def start_lan():
    global LAN_READY, LAN_ERROR
    try:
        make_identity()
        server = QuietServer(("0.0.0.0", LAN_PORT), Handler)
        server.is_control = False
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(*CERT)
        server.socket = context.wrap_socket(server.socket, server_side=True)
        LAN_READY = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
        threading.Thread(target=discovery, daemon=True).start()
    except Exception as e:
        LAN_ERROR = "Wi-Fi 互传暂不可用：" + str(e)


def main():
    global ROOT, TOOLS, TOKEN, DOWNLOADS, TRUSTED_WIRELESS
    parser = argparse.ArgumentParser()
    parser.add_argument("--tools", required=True)
    parser.add_argument("--data", required=True)
    parser.add_argument("--downloads", required=True)
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()
    ROOT, TOOLS, DOWNLOADS = Path(args.data), Path(args.tools), Path(args.downloads)
    TOKEN = os.environ.pop("LINKDESK_TOKEN")
    ROOT.mkdir(parents=True, exist_ok=True)
    try:
        trusted = json.loads((ROOT / "wireless-trusted.json").read_text())
        TRUSTED_WIRELESS = {s for s in trusted if isinstance(s, str) and 0 < len(s) < 256}
    except (OSError, ValueError, TypeError):
        pass
    server = QuietServer(("127.0.0.1", args.port), Handler)
    server.is_control = True
    threading.Thread(target=poll_usb, daemon=True).start()
    threading.Thread(target=start_lan, daemon=True).start()
    print(json.dumps({"port": server.server_port}), flush=True)

    def stop(*_):
        STOP.set()
        with LOCK:
            children = list(CHILDREN) + list(MIRRORS.values())
            temporary = list(STAGING)
            qr_images = list(WECHAT_IMAGES)
        for serial in {entry[0] for entry in qr_images}:
            own = [entry for entry in qr_images if entry[0] == serial]
            script = "rm -f -- " + " ".join(shlex.quote(entry[1]) for entry in own)
            script += "; rmdir -- " + " ".join(shlex.quote(entry[2]) for entry in own)
            try:
                adb(serial, ["shell", "sh", "-c", shlex.quote(script)], timeout=2)
            except Exception:
                pass
        for p in children:
            if p.poll() is None:
                try:
                    p.terminate()
                    p.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    p.kill()
                except ProcessLookupError:
                    pass
        for path in temporary:
            try:
                path.unlink(missing_ok=True)
            except OSError:
                pass
        if NETWORK_ADB_PORT is not None:
            try:
                subprocess.run([str(TOOLS / "adb"), "-P", str(NETWORK_ADB_PORT), "kill-server"], timeout=3, capture_output=True)
                (ROOT / "network-adb.port").unlink(missing_ok=True)
            except (OSError, subprocess.SubprocessError):
                pass
        os._exit(0)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    # Avoid orphan services if the native host unexpectedly exits.
    parent = os.getppid()
    def watch_parent():
        while not STOP.wait(2):
            if os.getppid() != parent:
                stop()
    threading.Thread(target=watch_parent, daemon=True).start()
    server.serve_forever()


if __name__ == "__main__":
    main()
