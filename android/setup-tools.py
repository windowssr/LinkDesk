#!/usr/bin/python3
"""Fetch only the SDK files needed by this Java-only companion app."""
from pathlib import Path
import hashlib
import json
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".downloads/android"
TOOLS = ROOT / "android/.tools"
SDK = [
    ("platform-35_r02.zip", "0bb560a90a7a2cbd0dd8348224d518b638fe7949"),
    ("build-tools_r35_macosx.zip", "93ab8ce91230e067b5add4bfa79919c52b27f072"),
]


def download(url, path):
    if path.exists(): return
    print("Downloading " + path.name, flush=True)
    partial = path.with_suffix(path.suffix + ".partial")
    try:
        with urllib.request.urlopen(url, timeout=60) as source, partial.open("wb") as destination:
            for chunk in iter(lambda: source.read(1024 * 1024), b""): destination.write(chunk)
        partial.replace(path)
    finally: partial.unlink(missing_ok=True)


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    TOOLS.mkdir(parents=True, exist_ok=True)
    manifest = TOOLS / 'sdk-files.json'
    expected_sdk = dict(SDK)
    if manifest.exists():
        saved = json.loads(manifest.read_text())
        if saved.get('sdk') == expected_sdk and saved.get('files') and all((TOOLS / name).is_file() and hashlib.sha256((TOOLS / name).read_bytes()).hexdigest() == digest for name,digest in saved['files'].items()):
            print('Minimal Android SDK verified', flush=True)
            return
    extracted = {}
    for name, expected in SDK:
        archive = CACHE / name
        download("https://dl.google.com/android/repository/" + name, archive)
        if hashlib.sha1(archive.read_bytes()).hexdigest() != expected: raise ValueError("SDK checksum mismatch: " + name)
        with zipfile.ZipFile(archive) as package:
            for member in package.infolist():
                parts = Path(member.filename).parts
                if len(parts) < 2 or member.is_dir(): continue
                relative = Path(*parts[1:])
                if ".." in relative.parts: raise ValueError("Invalid SDK path")
                if name.startswith("platform-"):
                    if str(relative) != "android.jar": continue
                elif str(relative) not in ["aapt2", "zipalign", "lib/d8.jar", "lib/apksigner.jar"] and relative.parts[0] != "lib64": continue
                target = TOOLS / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(package.read(member))
                target.chmod(0o755 if relative.name in ["aapt2", "zipalign"] else 0o644)
                extracted[str(relative)] = hashlib.sha256(target.read_bytes()).hexdigest()
    manifest.write_text(json.dumps({'sdk':expected_sdk,'files':extracted},indent=2)+'\n')
    print("Minimal Android SDK ready", flush=True)


if __name__ == "__main__": main()
