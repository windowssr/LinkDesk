#!/usr/bin/python3
"""Package an already built Mac app, with notices, sources and checksums."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def run(args):
    subprocess.run([str(x) for x in args], check=True)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""): h.update(block)
    return h.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, default=ROOT / "build/LinkDesk.app")
    args = parser.parse_args()
    app = args.app.resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT):
        raise RuntimeError("Commit the release inputs before packaging")
    manifest_path = ROOT / "Resources/ThirdParty/sources.json"
    manifest = json.loads(manifest_path.read_text())
    cache = ROOT / ".downloads/release-sources"
    for component in manifest["components"]:
        archive = cache / component["file"]
        if not archive.is_file() or digest(archive) != component["sha256"]:
            raise RuntimeError("Missing or invalid source archive: " + component["file"])
    output = ROOT / "build/releases" / ("v" + version)
    output.mkdir(parents=True, exist_ok=True)
    run(["codesign", "--verify", "--deep", "--strict", app])
    with tempfile.TemporaryDirectory(prefix="staging-", dir=str(output)) as temporary:
        staging = Path(temporary)
        packaged_app = staging / "LinkDesk.app"
        run(["ditto", "--norsrc", "--noextattr", "--noqtn", app, packaged_app])
        resources = packaged_app / "Contents/Resources"
        shutil.copytree(ROOT / "Resources/ThirdParty", resources / "ThirdParty", dirs_exist_ok=True)
        for name in ["LICENSE", "THIRD_PARTY.md"]: shutil.copyfile(ROOT / name, resources / name)
        build_info = {"version": version, "build": info["CFBundleVersion"], "source_commit": commit,
                      "architecture": "arm64", "minimum_macos": "14.0", "notarized": False}
        (resources / "BUILD-INFO.json").write_text(json.dumps(build_info, indent=2) + "\n")
        forbidden = {".signing", "__pycache__", ".env", ".DS_Store"}
        for path in packaged_app.rglob("*"):
            if path.is_symlink(): raise RuntimeError("Unexpected release symlink: " + str(path.relative_to(packaged_app)))
            if path.name in forbidden or path.suffix in {".pem", ".p12", ".keychain-db", ".log", ".state"}:
                raise RuntimeError("Private or runtime file in app: " + str(path.relative_to(packaged_app)))
        mirror = resources / "tools/LinkDesk Mirror.app"
        run(["/usr/bin/python3", ROOT / "tools/sign-app.py", packaged_app, mirror])
        run(["codesign", "--verify", "--deep", "--strict", packaged_app])
        application_zip = output / ("LinkDesk-v" + version + "-macos-arm64.zip")
        run(["ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noqtn", packaged_app, application_zip])
        # Verify the actual distributed archive, including executable modes and
        # nested signatures, without registering or launching its UI.
        unpacked = staging / "roundtrip"
        run(["ditto", "-x", "-k", application_zip, unpacked])
        run(["codesign", "--verify", "--deep", "--strict", unpacked / "LinkDesk.app"])
        restored = json.loads((unpacked / "LinkDesk.app/Contents/Resources/BUILD-INFO.json").read_text())
        if restored != build_info: raise RuntimeError("Archive build metadata mismatch")
    sources_zip = output / ("LinkDesk-v" + version + "-third-party-sources.zip")
    with zipfile.ZipFile(sources_zip, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.write(manifest_path, "sources.json")
        archive.write(ROOT / "Resources/ThirdParty/README.md", "README.md")
        for component in manifest["components"]:
            if component["source_archive"]:
                archive.write(cache / component["file"], "sources/" + component["file"], compress_type=zipfile.ZIP_STORED)
    sums = "".join(digest(path) + "  " + path.name + "\n" for path in [application_zip, sources_zip])
    (output / "SHA256SUMS.txt").write_text(sums)
    print(sums, end="")
    print("Release archives verified:", output)


if __name__ == "__main__": main()
