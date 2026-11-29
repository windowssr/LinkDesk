#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build .build-cache
xcrun swiftc -swift-version 5 -parse-as-library -D SCREENSHOT_EXPORT -O \
  -module-cache-path "$PWD/.build-cache" -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework WidgetKit -framework Vision \
  -framework ScreenCaptureKit -framework CoreImage \
  Sources/*.swift Widgets/LinkDeskWidget.swift tools/make-screenshots.swift -o build/make-screenshots
build/make-screenshots "$PWD/docs/screenshots"
