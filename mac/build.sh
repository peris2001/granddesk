#!/bin/bash
# mac/build.sh
# Μεταγλωττίζει το GrandDesk.app (Apple Silicon και Intel) στον φάκελο build/.
set -euo pipefail
cd "$(dirname "$0")/.."; V=${1:-0.0.0}; B=${2:-1}; APP=build/GrandDesk.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for a in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target $a-apple-macos14.0 -module-name GrandDesk -framework Virtualization -framework IOKit -framework OpenDirectory \
    -o build/GrandDesk-$a mac/*.swift
done
lipo -create -output "$APP/Contents/MacOS/GrandDesk" build/GrandDesk-arm64 build/GrandDesk-x86_64
sed "s/VERSION/$V/; s/BUILD/$B/" mac/Info.plist > "$APP/Contents/Info.plist"
if [ -f mac/AppIcon.icns ]; then cp mac/AppIcon.icns "$APP/Contents/Resources/"; fi
codesign --force --options runtime --entitlements mac/GrandDesk.entitlements --sign - "$APP"
codesign --verify --strict --verbose=2 "$APP"; codesign -d --entitlements - "$APP" 2>/dev/null | grep -q virtualization
echo "Έτοιμο: $APP"
