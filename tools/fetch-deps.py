#!/usr/bin/python3
"""Fetch the pinned upstream release, verifying it before safe extraction."""
import hashlib
from pathlib import Path
import shutil
import tarfile
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
RELEASE = "scrcpy-macos-aarch64-v5.0.1"
SHA256 = "33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b"
URL = "https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/" + RELEASE + ".tar.gz"
REQUIRED = {"adb", "scrcpy", "scrcpy-server", "LICENSE", "scrcpy.png", "disconnected.png"}


def verify(archive):
    digest = hashlib.sha256()
    with archive.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != SHA256:
        raise ValueError("scrcpy archive SHA-256 mismatch; refusing to extract")


def extract(archive, target):
    # Do not extract arbitrary archive paths, links or device files.
    with tarfile.open(archive, "r:gz") as source:
        for name in sorted(REQUIRED):
            member = source.getmember(RELEASE + "/" + name)
            if not member.isfile() or member.size > 100 * 1024 * 1024:
                raise ValueError("Unexpected release member: " + name)
            with source.extractfile(member) as incoming, (target / name).open("wb") as outgoing:
                shutil.copyfileobj(incoming, outgoing)
            (target / name).chmod(0o755 if name in {"adb", "scrcpy"} else 0o644)


def main():
    target = ROOT / "tools" / RELEASE
    if all((target / name).is_file() for name in REQUIRED):
        return
    cache = ROOT / ".downloads"
    cache.mkdir(exist_ok=True)
    archive = cache / (RELEASE + ".tar.gz")
    if not archive.exists():
        print("Downloading official scrcpy 5.0.1 ARM64 release…", flush=True)
        partial = archive.with_suffix(archive.suffix + ".partial")
        try:
            request = urllib.request.Request(URL, headers={"User-Agent": "LinkDesk-build"})
            with urllib.request.urlopen(request, timeout=60) as incoming, partial.open("wb") as outgoing:
                shutil.copyfileobj(incoming, outgoing)
            partial.replace(archive)
        finally:
            partial.unlink(missing_ok=True)
    verify(archive)
    with tempfile.TemporaryDirectory(prefix="linkdesk-deps-", dir=str(ROOT / "tools")) as staging:
        extract(archive, Path(staging))
        target.mkdir(exist_ok=True)
        for name in REQUIRED:
            (Path(staging) / name).replace(target / name)
    print("scrcpy dependencies ready (SHA-256 verified)")


if __name__ == "__main__":
    main()
