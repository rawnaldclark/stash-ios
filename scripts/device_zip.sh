#!/bin/bash
# Builds a scheme's tests for a real iPhone and packs them as Firebase Test Lab wants them: device_zip.sh <scheme> <zip>[:<Class/test>]...
# One zip for each, with all of its tests or only that one. The signature is one of our own making: Test Lab puts its own in its place.
set -euo pipefail
SCHEME=$1; shift; HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$PWD; OUT=$PWD/device-$SCHEME
xcodebuild -project Stash.xcodeproj -scheme "$SCHEME" -configuration Debug -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$OUT" \
  CODE_SIGNING_ALLOWED=NO build-for-testing | grep -E 'error:|\*\*' | sort -u | tail -40
cd "$OUT/Build/Products"
find Debug-iphoneos -mindepth 1 -maxdepth 1 ! -name '*.app' -exec rm -rf {} +
# From the inside out: what is in a bundle first.
find Debug-iphoneos -depth \( -name '*.dylib' -o -name '*.framework' -o -name '*.xctest' -o -name '*.app' \) -print0 | while IFS= read -r -d '' part; do
  codesign --force --sign - --timestamp=none "$part"
done
for app in Debug-iphoneos/*.app; do codesign --verify --deep --verbose "$app"; done
RUN=$(ls *.xctestrun)
cp "$RUN" "$ROOT/whole.xctestrun"
for want in "$@"; do
  ZIP=${want%%:*}; ONLY=${want#"$ZIP"}; ONLY=${ONLY#:}
  cp "$ROOT/whole.xctestrun" "$RUN"
  if [ -n "$ONLY" ]; then python3 "$HERE/only_tests.py" "$RUN" "$RUN" "$ONLY"; fi
  zip -qry "$ROOT/$ZIP" Debug-iphoneos "$RUN"
  ls -l "$ROOT/$ZIP" && shasum -a 256 "$ROOT/$ZIP" && unzip -l "$ROOT/$ZIP" | grep -E 'xctestrun|\.app/$'
done
