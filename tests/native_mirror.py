#!/usr/bin/python3
"""Exercise the real Objective-C bridge and JSON wire types without a phone."""
import os
from pathlib import Path
import subprocess
import tempfile

project = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="linkdesk-pin-native-") as directory:
    root = Path(directory)
    library = root / "MirrorWindow.dylib"
    executable = root / "mirror-window-test"
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-dynamiclib", "-O2", "-framework", "AppKit",
                    str(project / "Native/MirrorWindow.m"), "-o", str(library)], check=True)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-O2", "-framework", "AppKit",
                    str(project / "tests/mirror_window.m"), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], env=dict(os.environ, DYLD_INSERT_LIBRARIES=str(library),
                   LINKDESK_MIRROR_CONTROL=str(root / "control.json")), timeout=8, check=True)
