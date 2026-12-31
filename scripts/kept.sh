#!/bin/bash
# The older Stash's own code leaves sign-ins and settings on a simulator, this build goes over it, and its code looks for them:
# kept.sh <folder of the older Stash> <the older one's name>
set -euo pipefail
OLD=$1; NAME=$2; ID=app.stashfm.ios
PHONE=$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl bootstatus "$PHONE" -b > /dev/null
xcrun simctl uninstall "$PHONE" $ID
try() { # <folder> <test>
  local log; log=$(mktemp)
  (cd "$1" && xcodebuild -project Stash.xcodeproj -scheme Stash -configuration Debug -destination "id=$PHONE" -derivedDataPath build ARCHS="$(uname -m)" CODE_SIGN_IDENTITY=- \
    -parallel-testing-enabled NO "-only-testing:StashTests/KeptTests/$2" test-without-building) > "$log" 2>&1 || { grep -E "KEPT|error:|Executed|crash" "$log" | tail -30; echo "::error::$NAME, $2 failed"; exit 1; }
  grep -E "KEPT|Executed" "$log" | sort -u
}
xcrun simctl install "$PHONE" "$OLD/build/Build/Products/Debug-iphonesimulator/Stash.app"
xcrun simctl launch "$PHONE" $ID -tab library > /dev/null; sleep 8
try "$OLD" testLeave
FOLDER=$(xcrun simctl get_app_container "$PHONE" $ID data)
try . testFind
[ "$FOLDER" = "$(xcrun simctl get_app_container "$PHONE" $ID data)" ] || echo "(iOS moved its folder, as an update does)"
echo "$NAME: sign-ins, schedule, download choices and last searches are there after the update"
