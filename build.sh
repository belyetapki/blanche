#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
app="$HOME/Applications/Blanche.app"
mkdir -p "$app/Contents/MacOS"
swiftc -O -swift-version 5 -parse-as-library -framework AppKit -framework UserNotifications \
  "$root/menubar/StatusLogic.swift" \
  "$root/menubar/Blanche.swift" \
  -o "$app/Contents/MacOS/Blanche"
cp "$root/Info.plist" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
pkill -x BlancStatus || true
pkill -x Blanche || true
open "$app"
