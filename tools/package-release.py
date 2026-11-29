#!/usr/bin/python3
"""Package an already built Mac app, with notices, sources and checksums."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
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
    parser.add_argument("--release-tag", help="Release tag, for example v0.3.0-beta.1")
    parser.add_argument("--apk", type=Path, help="Include a signed companion APK")
    parser.add_argument("--relay", action="store_true", help="Include a clean relay deployment archive")
    args = parser.parse_args()
    app = args.app.resolve()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    tag = args.release_tag or "v" + version
    if not re.fullmatch(r"v\d+\.\d+\.\d+(?:-[A-Za-z0-9.-]+)?", tag) or not (tag == "v" + version or tag.startswith("v" + version + "-")):
        raise ValueError("Release tag must match the app version")
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if subprocess.check_output(["git", "status", "--porcelain"], cwd=ROOT):
        raise RuntimeError("Commit the release inputs before packaging")
    manifest_path = ROOT / "Resources/ThirdParty/sources.json"
    manifest = json.loads(manifest_path.read_text())
    cache = ROOT / ".downloads/release-sources"
    for component in manifest["components"]:
        if not component["source_archive"]: continue
        archive = cache / component["file"]
        if not archive.is_file() or digest(archive) != component["sha256"]:
            raise RuntimeError("Missing or invalid source archive: " + component["file"])
    output = ROOT / "build/releases" / tag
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
                      "release": tag, "channel": "prerelease" if "-" in tag else "stable",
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
        application_zip = output / ("LinkDesk-" + tag + "-macos-arm64.zip")
        run(["ditto", "-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noqtn", packaged_app, application_zip])
        # Verify the actual distributed archive, including executable modes and
        # nested signatures, without registering or launching its UI.
        unpacked = staging / "roundtrip"
        run(["ditto", "-x", "-k", application_zip, unpacked])
        run(["codesign", "--verify", "--deep", "--strict", unpacked / "LinkDesk.app"])
        restored = json.loads((unpacked / "LinkDesk.app/Contents/Resources/BUILD-INFO.json").read_text())
        if restored != build_info: raise RuntimeError("Archive build metadata mismatch")
    sources_zip = output / ("LinkDesk-" + tag + "-third-party-sources.zip")
    with zipfile.ZipFile(sources_zip, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.write(manifest_path, "sources.json")
        archive.write(ROOT / "Resources/ThirdParty/README.md", "README.md")
        for component in manifest["components"]:
            if component["source_archive"]:
                archive.write(cache / component["file"], "sources/" + component["file"], compress_type=zipfile.ZIP_STORED)
        if args.apk:
            archive.write(ROOT / "android/dependencies.json", "android/dependencies.json")
            for license_path in sorted((ROOT / "android/licenses").glob("*.txt")):
                archive.write(license_path, "android/licenses/" + license_path.name)
    assets = [application_zip, sources_zip]
    if args.apk:
        apk = args.apk.resolve()
        with zipfile.ZipFile(apk) as package:
            android_info = json.loads(package.read("assets/BUILD-INFO.json"))
            if android_info.get("source_commit") != commit or android_info.get("dirty") is not False:
                raise RuntimeError("APK must be built from the clean release commit")
            if android_info.get("version") != tag.removeprefix("v"):
                raise RuntimeError("APK version must match the release tag")
            for required in ["assets/LICENSE-LinkDesk.txt", "assets/licenses/Java-WebSocket.txt", "assets/licenses/SLF4J.txt", "assets/licenses/ZXing.txt"]:
                if not package.read(required): raise RuntimeError("Missing APK license")
        destination = output / ("LinkDeskCompanion-" + tag + "-android.apk")
        shutil.copyfile(apk, destination)
        assets.append(destination)
    if args.relay:
        relay_zip = output / ("LinkDesk-" + tag + "-relay.zip")
        prefix = "LinkDesk-relay/"
        with zipfile.ZipFile(relay_zip, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for name in ["server.mjs", "package.json", "package-lock.json", "compose.yml", "Dockerfile", ".dockerignore", ".env.example", "README.md"]:
                archive.write(ROOT / "relay" / name, prefix + name)
            archive.write(ROOT / "docs/REMOTE.md", prefix + "REMOTE.md")
            archive.write(ROOT / "LICENSE", prefix + "LICENSE")
            archive.write(ROOT / "THIRD_PARTY.md", prefix + "THIRD_PARTY.md")
            archive.writestr(prefix + "BUILD-INFO.json", json.dumps({"release": tag, "source_commit": commit}, indent=2) + "\n")
        assets.append(relay_zip)
    sums = "".join(digest(path) + "  " + path.name + "\n" for path in assets)
    (output / "SHA256SUMS.txt").write_text(sums)
    print(sums, end="")
    print("Release archives verified:", output)


if __name__ == "__main__": main()
