#!/usr/bin/python3
"""Sign with the private project keychain; restore the user's search list."""
from pathlib import Path
import shlex
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
security = "/usr/bin/security"
old = shlex.split(subprocess.check_output([security, "list-keychains", "-d", "user"], text=True))
try:
    subprocess.run(["/usr/bin/python3", str(root / "tools/setup-signing.py")], check=True)
    keychain = str(root / ".signing/linkdesk.keychain-db")
    identity = (root / ".signing/identity").read_text().strip()
    subprocess.run([security, "list-keychains", "-d", "user", "-s"] + old + ([] if keychain in old else [keychain]), check=True)
    targets = [(sys.argv[2], "local.linkdesk.mirror"), (sys.argv[1], "local.linkdesk.mac")]
    window_control = Path(sys.argv[2]) / "Contents/Frameworks/LinkDeskMirror.dylib"
    if window_control.is_file():
        targets.insert(0, (str(window_control), "local.linkdesk.mirror.window"))
    helper = Path(sys.argv[1]) / "Contents/Helpers/LinkDesk Network.app"
    if helper.is_dir():
        targets.insert(0, (str(helper), "local.linkdesk.network"))
    widget = Path(sys.argv[1]) / "Contents/PlugIns/LinkDeskWidget.appex"
    if widget.is_dir():
        targets.insert(0, (str(widget), "local.linkdesk.mac.widget"))
    for path, identifier in targets:
        requirement = 'designated => identifier "' + identifier + '" and anchor H"' + identity + '"'
        command = ["/usr/bin/codesign", "--force", "--sign", identity, "--keychain", keychain, "--timestamp=none",
                   "--identifier", identifier, "-r=" + requirement]
        if identifier == "local.linkdesk.mac.widget":
            command += ["--entitlements", str(root / "Resources/Widget.entitlements")]
        subprocess.run(command + [path], check=True)
finally:
    subprocess.run([security, "list-keychains", "-d", "user", "-s"] + old, check=True)
