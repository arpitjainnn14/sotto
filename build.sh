#!/bin/zsh
# Builds "Sotto.app" in this folder.
set -e
cd "${0:A:h}"
APP="Sotto.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp Sotto.icns "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-macosx27.0 Sources/*.swift -o "$APP/Contents/MacOS/Sotto"
# Local signature, tied to no developer certificate. macOS may ask for the audio permission again after a rebuild.
codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
