#!/bin/sh
# Builds build/SpaceGrid.app. `./build.sh install` also copies it to /Applications and relaunches it.
set -e
cd "$(dirname "$0")"
APP=build/SpaceGrid.app
rm -rf build
mkdir -p "$APP/Contents/MacOS"
clang -c -O2 -Wall -mmacosx-version-min=14.0 vendor/iss/ISS.c -o build/ISS.o
clang -c -O2 -Wall -mmacosx-version-min=14.0 vendor/iss/event_serialize.c -o build/event_serialize.o
swiftc -O -swift-version 5 -target arm64-apple-macos14 -import-objc-header bridge.h Sources/*.swift build/*.o \
  -F /System/Library/PrivateFrameworks -framework SkyLight -framework MultitouchSupport -o "$APP/Contents/MacOS/SpaceGrid"
cp Info.plist "$APP/Contents/"
# A stable signing identity keeps the Accessibility and Screen Recording grants across rebuilds.
# Without one it signs ad hoc, and macOS asks for the permissions again after every rebuild.
if [ -z "$SIGN_IDENTITY" ]; then
  security find-identity -v -p codesigning | grep -q "Apple Development" && SIGN_IDENTITY="Apple Development" || SIGN_IDENTITY=-
fi
codesign --force --sign "$SIGN_IDENTITY" "$APP"
"$APP/Contents/MacOS/SpaceGrid" --self-test

if [ "$1" = install ]; then
  pkill -x SpaceGrid || true
  rm -rf /Applications/SpaceGrid.app
  ditto "$APP" /Applications/SpaceGrid.app
  open /Applications/SpaceGrid.app
  echo "installed and launched /Applications/SpaceGrid.app"
fi
