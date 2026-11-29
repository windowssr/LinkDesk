#!/bin/zsh
set -euo pipefail
if (( $# != 1 )); then
  print 'Usage: tools/test-remote.sh /absolute/path/to/private-server-config.json'
  exit 2
fi
config="${1:A}"
cd "${0:A:h:h}"
[[ -f "$config" && -d relay/node_modules/ws ]] || { print 'Config file and relay npm dependencies are required'; exit 2; }
mkdir -p build .build-cache
xcrun swiftc -swift-version 5 -parse-as-library -D SCREENSHOT_EXPORT -D REMOTE_INTEGRATION_TEST \
  -module-cache-path "$PWD/.build-cache" -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework Vision -framework ScreenCaptureKit \
  -framework CoreImage -framework CryptoKit -framework Security \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PWD/Resources/Info.plist" \
  Sources/*.swift tests/remote_e2e.swift -o build/remote-integration-test
node tests/remote-e2e.mjs "$config"
