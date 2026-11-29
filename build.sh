#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
/usr/bin/python3 tools/fetch-deps.py
app="${LINKDESK_APP_PATH:-$PWD/build/LinkDesk.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/backend" "$app/Contents/Resources/tools" .build-cache
network="$app/Contents/Helpers/LinkDesk Network.app"
mkdir -p "$network/Contents/MacOS"
network_hash=$(cat Native/NetworkHelper.swift Resources/NetworkInfo.plist | shasum -a 256 | cut -d ' ' -f 1)
if [[ ! -x "$network/Contents/MacOS/LinkDeskNetwork" || ! -f build/network-helper.sha256 || "$(cat build/network-helper.sha256)" != "$network_hash" ]]; then
  xcrun swiftc -swift-version 5 -parse-as-library -O -module-cache-path "$PWD/.build-cache" \
    -target arm64-apple-macos14.0 -framework AppKit \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/Resources/NetworkInfo.plist" \
    Native/NetworkHelper.swift -o "$network/Contents/MacOS/LinkDeskNetwork"
  print -r -- "$network_hash" > build/network-helper.sha256
fi
cp Resources/NetworkInfo.plist "$network/Contents/Info.plist"
xcrun swiftc -swift-version 5 -parse-as-library -O -module-cache-path "$PWD/.build-cache" \
  -target arm64-apple-macos14.0 -framework AppKit -framework SwiftUI -framework Vision \
  -framework ScreenCaptureKit -framework CoreImage -framework CryptoKit -framework Security \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/Resources/Info.plist" \
  Sources/*.swift -o "$app/Contents/MacOS/LinkDesk"
cp backend/*.py "$app/Contents/Resources/backend/"
if [[ -d Resources/ThirdParty ]]; then
  cp -R Resources/ThirdParty "$app/Contents/Resources/"
fi
cp LICENSE THIRD_PARTY.md "$app/Contents/Resources/"
cp tools/scrcpy-macos-aarch64-v5.0.1/{scrcpy,adb,scrcpy-server,LICENSE,scrcpy.png,disconnected.png} "$app/Contents/Resources/tools/"
mirror="$app/Contents/Resources/tools/LinkDesk Mirror.app"
mkdir -p "$mirror/Contents/MacOS" "$mirror/Contents/Resources" "$mirror/Contents/Frameworks"
mv "$app/Contents/Resources/tools/scrcpy" "$mirror/Contents/MacOS/scrcpy"
xcrun clang -fobjc-arc -dynamiclib -O2 -target arm64-apple-macos14.0 \
  -framework AppKit Native/MirrorWindow.m -o "$mirror/Contents/Frameworks/LinkDeskMirror.dylib"
cp Resources/MirrorInfo.plist "$mirror/Contents/Info.plist"
cp Resources/Info.plist "$app/Contents/Info.plist"
widget="$app/Contents/PlugIns/LinkDeskWidget.appex"
mkdir -p "$widget/Contents/MacOS"
cp Resources/WidgetInfo.plist "$widget/Contents/Info.plist"
xcrun swiftc -swift-version 5 -parse-as-library -application-extension -O \
  -module-cache-path "$PWD/.build-cache" -target arm64-apple-macos14.0 \
  -framework SwiftUI -framework WidgetKit -framework Foundation \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/Resources/WidgetInfo.plist" \
  Sources/LaunchAction.swift Widgets/LinkDeskWidget.swift -o "$widget/Contents/MacOS/LinkDeskWidget"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$app/Contents/Resources/"
  cp Resources/AppIcon.icns "$mirror/Contents/Resources/"
fi
/usr/bin/python3 tools/sign-app.py "$app" "$mirror"
codesign --verify --deep --strict "$app"
print "Built: $app"
