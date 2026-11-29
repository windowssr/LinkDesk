#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
if [[ ! -x build/LinkDesk.app/Contents/MacOS/LinkDesk ]]; then
  ./build.sh
fi
open "$PWD/build/LinkDesk.app"
