#!/usr/bin/python3
"""Collect pinned upstream sources and notices for binary redistribution."""
import hashlib
import json
from pathlib import Path
import tarfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".downloads/release-sources"
NOTICES = ROOT / "Resources/ThirdParty"
SCRCPY_COMMIT = "a60891aea193d92e7e5c3942700eca63f9d19a5f"
DEPENDENCIES = [
    ("scrcpy", "5.0.1", "Apache-2.0", "scrcpy-5.0.1.tar.gz", "https://github.com/Genymobile/scrcpy/archive/" + SCRCPY_COMMIT + ".tar.gz", None),
    ("FFmpeg", "9.0.2", "LGPL-2.1-or-later", "ffmpeg-9.0.2.tar.xz", "https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz", "8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e"),
    ("SDL", "3.4.18", "Zlib", "sdl-3.4.18.tar.gz", "https://github.com/libsdl-org/SDL/archive/refs/tags/release-3.4.18.tar.gz", "c4b08b950bd29d83caae0ab8d884298d27046a9d30700fb42841c50992665c90"),
    ("libusb", "1.0.30", "LGPL-2.1-or-later", "libusb-1.0.30.tar.gz", "https://github.com/libusb/libusb/archive/refs/tags/v1.0.30.tar.gz", "2ae28adb0bb9558c86135c4e1c11b320b0805461e207a64a6e520a114094bf07"),
    ("dav1d", "1.5.4", "BSD-2-Clause", "dav1d-1.5.4.tar.xz", "https://downloads.videolan.org/pub/videolan/dav1d/1.5.4/dav1d-1.5.4.tar.xz", "686616b7c69eb88d44459391ab25cac13b6647a3b288835c5784e71c1514a5c5"),
    ("zlib", "1.3.2", "Zlib", "zlib-1.3.2.tar.gz", "https://github.com/madler/zlib/archive/refs/tags/v1.3.2.tar.gz", None),
    ("ADB", "37.0.1", "Apache-2.0 and third-party notices", "platform-tools-37.0.1-darwin.zip", "https://dl.google.com/android/repository/platform-tools_r37.0.1-darwin.zip", "ee39ad5967e95c2a07f04dbcbde96b1a0c916ba376096db5d2f498b7727a5d1d"),
]


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""): h.update(block)
    return h.hexdigest()


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    NOTICES.mkdir(parents=True, exist_ok=True)
    manifest = NOTICES / "sources.json"
    previous = {x["file"]: x for x in json.loads(manifest.read_text())["components"]} if manifest.exists() else {}
    components = []
    for name, version, license_name, filename, url, expected in DEPENDENCIES:
        path = CACHE / filename
        if not path.exists():
            print("Downloading " + filename, flush=True)
            request = urllib.request.Request(url, headers={"User-Agent": "LinkDesk-release"})
            partial = path.with_suffix(path.suffix + ".partial")
            try:
                with urllib.request.urlopen(request, timeout=60) as incoming, partial.open("wb") as outgoing:
                    for block in iter(lambda: incoming.read(1024 * 1024), b""): outgoing.write(block)
                partial.replace(path)
            finally: partial.unlink(missing_ok=True)
        actual = digest(path)
        locked = previous.get(filename, {})
        expected = expected or (locked.get("sha256") if locked.get("url") == url else None)
        if expected and actual != expected: raise ValueError("Source checksum mismatch: " + filename)
        destination = NOTICES / name
        destination.mkdir(exist_ok=True)
        if name == "ADB":
            with zipfile.ZipFile(path) as archive:
                notice = archive.read("platform-tools/NOTICE.txt")
                (destination / "NOTICE.txt").write_bytes(notice)
                local_adb = ROOT / "tools/scrcpy-macos-aarch64-v5.0.1/adb"
                if hashlib.sha256(archive.read("platform-tools/adb")).hexdigest() != digest(local_adb):
                    raise ValueError("ADB binary does not match the pinned notice distribution")
        else:
            found = False
            with tarfile.open(path) as archive:
                for member in archive.getmembers():
                    parts = Path(member.name).parts
                    if not member.isfile() or len(parts) != 2: continue
                    basename = parts[-1]
                    if basename.upper().startswith(("LICENSE", "COPYING", "COPYRIGHT", "NOTICE")):
                        data = archive.extractfile(member).read()
                        (destination / basename).write_bytes(data)
                        found = True
                    elif name == "zlib" and basename == "zlib.h":
                        header = archive.extractfile(member).read().decode()
                        (destination / "LICENSE.txt").write_text(header[:header.index("*/") + 2] + "\n")
                        found = True
            if not found: raise ValueError("No license found for " + name)
        components.append({"name": name, "version": version, "license": license_name, "file": filename,
                           "url": url, "sha256": actual, "source_archive": name != "ADB"})
        print("Verified " + filename, flush=True)
    manifest.write_text(json.dumps({"scrcpy_commit": SCRCPY_COMMIT, "components": components}, indent=2, ensure_ascii=False) + "\n")
    print("Third-party notices and source manifest ready", flush=True)


if __name__ == "__main__": main()
