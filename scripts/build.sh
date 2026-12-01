#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="build/九条.app"
mkdir -p "$app/Contents/"{MacOS,Resources,Helpers}
flags=(-fobjc-arc -mmacosx-version-min=12.0 -arch arm64 -arch x86_64 -framework AppKit)
xcrun clang "${flags[@]}" -framework Carbon -framework Quartz -framework ImageIO Sources/Main.m -o "$app/Contents/MacOS/NineNotes"
xcrun clang "${flags[@]}" Sources/Collect.m -o "$app/Contents/Helpers/Collect"
cp Resources/Info.plist "$app/Contents/"
ditto Resources/9Notes.popclipext "$app/Contents/Resources/9Notes.popclipext"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --keepParent "$app" build/9Notes-macOS.zip
