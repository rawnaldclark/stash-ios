#!/bin/bash
# Gives an older Stash music in an iPhone simulator, puts this build over it and says what is still there; then the older one over this, and this once more:
# over.sh <the older Stash.app> <this Stash.app> <the older one's name>
set -euo pipefail
OLD=$1; NEW=$2; NAME=$3; ID=app.stashfm.ios
HERE=$(cd "$(dirname "$0")" && pwd)
PHONE=$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl bootstatus "$PHONE" -b > /dev/null
xcrun simctl uninstall "$PHONE" $ID

run() { # <seconds> <launch arguments...>
  local wait=$1; shift
  xcrun simctl launch --terminate-running-process "$PHONE" $ID "$@" > /dev/null
  sleep "$wait"
  local running; running=$(xcrun simctl spawn "$PHONE" launchctl list)
  if [[ "$running" != *"$ID"* ]]; then echo "::error::Stash is not running after: $*"; exit 1; fi
}

kept() { # <file>: every song with its heart, plays and file, and every playlist with its songs
  xcrun simctl terminate "$PHONE" $ID 2> /dev/null || true; sleep 1
  local stash; stash="$(xcrun simctl get_app_container "$PHONE" $ID data)/Library/Application Support/Stash"
  {
    sqlite3 "$stash/library.db" "select 'song', id, title, artist, album, duration_ms, file_name, format, added_at, liked_at, play_count from tracks order by id"
    sqlite3 "$stash/library.db" "select 'playlist', id, service, ref, name, kind, is_on from playlists order by id"
    sqlite3 "$stash/library.db" "select 'in playlist', p.playlist_id, p.position, s.title, s.artists, s.added_at from playlist_songs p join songs s on s.id = p.song_id order by 2, 3"
    (cd "$stash" && find . -type f \( -name '*.mp3' -o -name '*.flac' -o -name '*.m4a' \) -exec shasum {} + | sort -k 2)
  } > "$1"
}

xcrun simctl install "$PHONE" "$OLD"
run 4 -tab library
DATA=$(xcrun simctl get_app_container "$PHONE" $ID data)
mkdir -p "$DATA/Documents/Demo" && cp "$HERE"/demo/* "$DATA/Documents/Demo/"
run 15 -tab library -demo YES
run 12 -tab sync -accounts YES -connected YES -pretend YES
kept before.txt
xcrun simctl install "$PHONE" "$NEW"
run 10 -tab library
kept after.txt
# And its songs still play.
run 8 -tab library -demo YES -sheet player
kept played.txt
echo "$NAME left: $(grep -c '^song' before.txt) songs, $(grep -c '^playlist' before.txt) playlists, $(grep -c '^in playlist' before.txt) entries in them, $(grep -cE '\.(mp3|flac|m4a)$' before.txt) files"
if diff before.txt after.txt; then echo "All of it is there after the update"; else echo "::error::The update changed what $NAME left"; exit 1; fi

# The way back: the older one can't open a library that this build has opened. What matters is that it leaves it alone.
LOGS=~/Library/Logs/DiagnosticReports
back() { # <what this is>: the older one starts on whatever is there; says whether it stays on, and if not, where it ended
  touch "$HERE/.before"
  xcrun simctl launch --terminate-running-process "$PHONE" $ID -tab library > /dev/null || true
  sleep 15
  local running; running=$(xcrun simctl spawn "$PHONE" launchctl list)
  if [[ "$running" == *"$ID"* ]]; then echo "$NAME stays on $1"; else
    echo "::warning::$NAME ends by itself $1"
    xcrun simctl spawn "$PHONE" log show --last 2m --style compact --predicate 'eventMessage CONTAINS "app.stashfm.ios" AND eventMessage CONTAINS "exited"' | grep -aoE "Process exited.*|domain:.*" | cut -c1-400 | tail -4 || true
    xcrun simctl spawn "$PHONE" log show --last 2m --style compact --predicate 'process == "Stash" AND (messageType == error OR messageType == fault OR eventMessage CONTAINS "Fatal")' | cut -c1-400 | tail -25 || true
    sleep 15
    find "$LOGS" -name 'Stash*' -newer "$HERE/.before" -exec python3 "$HERE/where_it_ended.py" {} \;
  fi
}
xcrun simctl install "$PHONE" "$OLD"
back "over a library of this build"
kept back.txt
if diff played.txt back.txt; then echo "$NAME, put back over this build, leaves the library as it is"; else echo "::error::$NAME changed the library"; exit 1; fi
xcrun simctl install "$PHONE" "$NEW"
run 10 -tab library
kept again.txt
if diff played.txt again.txt; then echo "This build, once more over that, has all of it"; else echo "::error::Something is gone after going back and forth"; exit 1; fi

# Whether it is the library or the settings: the older one alone, on a library of its own that says it is from a newer version.
xcrun simctl uninstall "$PHONE" $ID
xcrun simctl install "$PHONE" "$OLD"
run 10 -tab library
xcrun simctl terminate "$PHONE" $ID; sleep 1
STASH="$(xcrun simctl get_app_container "$PHONE" $ID data)/Library/Application Support/Stash"
sqlite3 "$STASH/library.db" "pragma user_version = 9999"
back "with only the library's number from a newer version"
