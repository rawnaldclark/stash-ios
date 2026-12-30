#!/bin/bash
# Builds a scheme's tests for a real iPhone and packs them as Firebase Test Lab wants them: device_zip.sh <scheme> <zip>
# The signature is one of our own making: Test Lab puts its own in its place.
set -euo pipefail
SCHEME=$1; ZIP=$PWD/$2; OUT=$PWD/device-$SCHEME
xcodebuild -project Stash.xcodeproj -scheme "$SCHEME" -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$OUT" \
  CODE_SIGNING_ALLOWED=NO build-for-testing | grep -E 'error:|\*\*' | sort -u | tail -40
cd "$OUT/Build/Products"
find Debug-iphoneos -mindepth 1 -maxdepth 1 ! -name '*.app' -exec rm -rf {} +
# From the inside out: what is in a bundle first.
find Debug-iphoneos -depth \( -name '*.dylib' -o -name '*.framework' -o -name '*.xctest' -o -name '*.app' \) -print0 | while IFS= read -r -d '' part; do
  codesign --force --sign - --timestamp=none "$part"
done
for app in Debug-iphoneos/*.app; do codesign --verify --deep --verbose "$app"; done
ls *.xctestrun
zip -qry "$ZIP" Debug-iphoneos ./*.xctestrun
ls -l "$ZIP"
