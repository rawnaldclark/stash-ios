#!/bin/bash
# Makes the two files for a real iPhone out of one build: phone_files.sh <Stash.app> <build number>
# One goes over the Stash that is on the phone. The other is an app of its own beside it, Stash Test, with an empty library.
set -euo pipefail
APP=$1; BUILD=$2
say() { # <app>: what it is, and which of its values are filled in, never the values
  read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2/Info.plist" 2> /dev/null || true; }
  for k in CFBundleDisplayName CFBundleIdentifier CFBundleShortVersionString CFBundleVersion MinimumOSVersion; do echo "$k: $(read_plist $k "$1")"; done
  for k in StashConfigURL StashConfigKey LastFmKey LastFmSecret LastFmServer; do
    if [ -n "$(read_plist $k "$1")" ]; then echo "$k: filled in"; else echo "$k: empty"; exit 1; fi
  done
  lipo -archs "$1/Stash"
}
pack() { # <file>
  zip -qry "$1" Payload && ls -l "$1" && shasum -a 256 "$1"
}
rm -rf Payload && mkdir Payload && cp -R "$APP" Payload/Stash.app
say Payload/Stash.app; pack "Stash-over-0.2.0-build-$BUILD.ipa"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.stashfm.ios.test" -c "Set :CFBundleDisplayName Stash Test" Payload/Stash.app/Info.plist
say Payload/Stash.app; pack "Stash-Test-beside-build-$BUILD.ipa"
