#!/bin/bash
# Test only: moodshots.sh <Stash.app> <folder>
set -uo pipefail
APP=$1; OUT=$2; ID=app.stashfm.ios; mkdir -p "$OUT"
one() { # <short name> <runtime>
  local v=$1 PHONE; PHONE=$(xcrun simctl create "mood $v" com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$2") || return
  xcrun simctl bootstatus "$PHONE" -b > /dev/null; xcrun simctl install "$PHONE" "$APP"
  pic() { xcrun simctl io "$PHONE" screenshot "$OUT/$v-$1.png" 2> /dev/null; }
  go() { xcrun simctl launch --terminate-running-process "$PHONE" $ID "$@" > /dev/null; }
  for look in light dark; do
    xcrun simctl ui "$PHONE" appearance $look
    # The real one, from nothing: no covers are kept from the time before.
    for how in now B C; do
      rm -rf "$(xcrun simctl get_app_container "$PHONE" $ID data)/Library/Caches/Moods"
      go -firstTab search -online YES -moodTry $how; sleep 5; pic $look-real-$how-05s; sleep 8; pic $look-real-$how-13s
    done
    # Once more, with the covers kept.
    go -firstTab search -online YES -moodTry now; sleep 6; pic $look-real-now-kept
    go -tab search -online YES -moods YES -moodTry now; sleep 6; pic $look-made-up
  done
  cat "$(xcrun simctl get_app_container "$PHONE" $ID data)"/Library/Application\ Support/*/log.txt "$(xcrun simctl get_app_container "$PHONE" $ID data)"/Library/Caches/*/log.txt 2> /dev/null | grep -c browse
  xcrun simctl shutdown "$PHONE"
}
R18=$(xcrun simctl list runtimes available | grep -oE 'com\.apple\.CoreSimulator\.SimRuntime\.iOS-18-[0-9-]*' | sort -V | tail -1)
RNEW=$(xcrun simctl list runtimes available | grep -oE 'com\.apple\.CoreSimulator\.SimRuntime\.iOS-26-[0-9-]*' | sort -V | tail -1)
echo "18: $R18, new: $RNEW"
[ -n "$R18" ] && one 18 "$R18"
[ -n "$RNEW" ] && one 26 "$RNEW"
ls "$OUT"
