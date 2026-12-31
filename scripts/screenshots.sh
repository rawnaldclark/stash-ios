#!/bin/bash
# Installs the app in an iPhone simulator and photographs its screens: screenshots.sh <Stash.app> <folder>
set -euo pipefail
APP=$1; OUT=$2; ID=app.stashfm.ios
HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"
PHONE=$(xcrun simctl list devices available | grep -E '^ +iPhone' | head -1 | grep -oE '[0-9A-F-]{36}')
xcrun simctl list devices available | grep "$PHONE"
xcrun simctl bootstatus "$PHONE" -b > /dev/null
xcrun simctl uninstall "$PHONE" $ID
xcrun simctl install "$PHONE" "$APP"

# The parts that wait for their first try on a real iPhone (App/Included.swift) are on in the pictures. The last ones show Stash as people get it.
EVERYTHING=YES
shot() { # <name> <seconds to wait> <launch arguments...>
  local name=$1 wait=$2; shift 2
  xcrun simctl launch --terminate-running-process "$PHONE" $ID -everything $EVERYTHING "$@" > /dev/null
  sleep "$wait"
  xcrun simctl io "$PHONE" screenshot "$OUT/$name.png" 2> /dev/null
  # Still running, or it crashed. (Read whole first: grep -q closing the pipe early fails the pipeline under pipefail.)
  local running; running=$(xcrun simctl spawn "$PHONE" launchctl list)
  if [[ "$running" != *"$ID"* ]]; then
    echo "::error::Stash is not running on $name"
    cp ~/Library/Logs/DiagnosticReports/Stash* "$OUT/" 2> /dev/null || true
    exit 1
  fi
}

xcrun simctl ui "$PHONE" appearance dark
shot dark-home-empty 4 -tab home
shot dark-library-empty 4 -tab library
shot dark-playlists-empty 4 -tab library -chip playlists
shot dark-sync-first 4 -tab sync
shot dark-sync-ready 4 -tab sync -accounts YES -connected YES -pretend waits
shot dark-sync-arrival 5 -tab sync -accounts YES -connected YES -pretend waits -sheet arrival
shot dark-home-connected 4 -tab home -accounts YES -connected YES -pretend waits
shot dark-library-connected 4 -tab library -accounts YES -connected YES -pretend waits
shot dark-sync-running 8 -tab sync -accounts YES -connected YES -pretend slow
shot dark-home-layout 5 -tab settings -page appearance -sheet layout
shot dark-home-rotation 5 -tab settings -page appearance -sheet rotation
shot dark-sync 8 -tab sync -accounts YES -connected YES -pretend YES
shot dark-sync-choose 6 -tab sync -accounts YES -connected YES -pretend YES -choose spotify
shot dark-sync-mixes 6 -tab sync -accounts YES -connected YES -pretend YES -choose spotify -list mixes
shot dark-sync-schedule 5 -tab sync -accounts YES -connected YES -sheet schedule
shot dark-sync-history 5 -tab sync -accounts YES -connected YES -page history
shot dark-downloads 5 -tab sync -accounts YES -connected YES -pretend slow -page downloads
shot dark-review 8 -tab sync -accounts YES -connected YES -pretend slow -page review
shot dark-review-find 9 -tab sync -accounts YES -connected YES -pretend slow -page review -ask find
shot dark-downloads-history 5 -tab sync -accounts YES -connected YES -pretend slow -page downloads -list history
shot dark-playlists 5 -tab library -chip playlists
shot dark-playlist 5 -tab library -chip playlists -playlist 'Night Drive'
shot dark-sync-undo 8 -tab sync -accounts YES -connected YES -pretend YES -fewer YES -page history
DATA=$(xcrun simctl get_app_container "$PHONE" $ID data)
mkdir -p "$DATA/Documents/Demo" && cp "$HERE"/demo/* "$DATA/Documents/Demo/"
shot dark-library 12 -tab library -demo YES
shot dark-player 5 -tab library -demo YES -sheet player
shot dark-player-square 5 -tab library -demo YES -sheet player -fullArt NO
shot dark-player-back 7 -tab library -demo YES -sheet player -fullArt NO -backs YES -ask back
shot dark-player-blurred 5 -tab library -demo YES -sheet player -fullArtBlend blurred -fullArtZoom 1.6 -fullArtPan fast
shot dark-queue 5 -tab library -demo YES -sheet queue
shot dark-artists 5 -tab library -demo YES -chip artists
shot dark-artist 5 -tab library -demo YES -chip artists -group 'Marlow Vane'
shot dark-album 5 -tab library -demo YES -chip albums -group Switchboard
shot dark-liked 5 -tab library -demo YES -chip liked
shot dark-sort 6 -tab library -demo YES -sheet sort
shot dark-sort-flac 6 -tab library -demo YES -sheet sort -library.filter flac -library.sort fileSize
shot dark-sort-artists 6 -tab library -demo YES -chip artists -sheet sort
shot dark-library-genres 7 -tab library -demo YES -genres YES -library.sort genre
shot dark-library-filter 6 -tab library -demo YES -library.filter flac -library.sort recentlyPlayed
shot dark-library-filter-none 6 -tab library -demo YES -library.filter notDownloaded -online YES
shot dark-liked-nothing 5 -tab library -demo YES -chip liked -query zzz
shot dark-artists-nothing 5 -tab library -demo YES -chip artists -query zzz
shot dark-home 6 -tab home -demo YES
shot dark-home-full 7 -tab home -demo YES -home full
shot dark-home-favorites 8 -tab home -demo YES -home full -favorite YES
shot dark-library-pinned 8 -tab library -chip playlists -demo YES -home full -favorite YES
shot dark-search 5 -tab search
shot dark-search-results 6 -tab search -search 'marlow vane'
shot dark-search-picked 8 -tab search -search 'marlow vane' -pick YES -pretend YES
shot dark-search-album 7 -tab search -search 'marlow vane' -album YES
shot dark-search-artist 7 -tab search -search 'marlow vane' -artist YES
shot dark-search-nothing 5 -tab search -search 'nothing here'
shot dark-search-offline 6 -tab search -search offline -demo YES
shot dark-accounts 5 -tab settings -page accounts
shot dark-accounts-profile 5 -tab settings -page accounts -accounts YES -connected YES
shot dark-accounts-profiles 5 -tab settings -page accounts -accounts YES -connected YES -sheet profile
shot dark-settings-lossless 5 -tab settings -lossless YES
shot dark-audio 5 -tab settings -page audio -lossless YES
shot dark-audio-check 5 -tab settings -page audio -lossless check
shot dark-audio-quality 5 -tab settings -page audio -sheet quality -lossless YES
shot dark-audio-flac 5 -tab settings -page audio -sheet flac -lossless YES
shot dark-about 5 -tab settings -page about
shot dark-about-notices 5 -tab settings -page about -sheet notices
shot dark-update 5 -tab settings -page about -update YES
shot dark-diagnostics 7 -tab settings -page diagnostics -accounts YES -demo YES -pretend YES
shot dark-downloads-spent 6 -tab sync -accounts YES -connected YES -pretend slow -page downloads -lossless spent
shot dark-signin-spotify 12 -tab settings -page accounts -signin spotify
shot dark-signin-youtube 12 -tab settings -page accounts -signin youtubeMusic
shot dark-community-invite 9 -tab home -demo YES -invite YES
shot dark-home-community 10 -tab home -demo YES -community YES
shot dark-community 8 -tab home -demo YES -community YES -posts everything
shot dark-community-new 8 -tab home -demo YES -community YES -posts new
shot dark-community-yours 7 -tab home -demo YES -community YES -posts yours
shot dark-community-post 8 -tab home -demo YES -community YES -posts Pretend1
shot dark-community-song 8 -tab home -demo YES -community YES -posts Pretend2
shot dark-community-own 8 -tab home -demo YES -community YES -posts Pretend9
shot dark-community-pick 8 -tab home -demo YES -community YES -offer pick
shot dark-community-offer 8 -tab home -demo YES -community YES -offer mix
shot dark-community-offer-song 8 -tab home -demo YES -community YES -offer song -shareName Rae
shot dark-community-gone 6 -tab home -demo YES -community YES -posts Pretend0
# Who is on the air, a station's page, and one that rests.
shot dark-community-live 8 -tab home -demo YES -community YES -posts live
shot dark-community-live-none 8 -tab home -demo YES -community YES -posts live -stations none
shot dark-community-station 8 -tab home -demo YES -community YES -posts Station1
shot dark-community-station-rest 8 -tab home -demo YES -community YES -posts Station6
shot dark-community-mine 8 -tab home -demo YES -community YES -posts mine
shot dark-community-mine-hours 8 -tab home -demo YES -community YES -posts mine -ask hours
xcrun simctl ui "$PHONE" appearance light
shot light-home-community 10 -tab home -demo YES -community YES
shot light-community 8 -tab home -demo YES -community YES -posts everything
shot light-community-offer 8 -tab home -demo YES -community YES -offer mix
shot light-community-live 8 -tab home -demo YES -community YES -posts live
shot light-community-post 8 -tab home -demo YES -community YES -posts Pretend1
shot light-home 6 -tab home -demo YES -home full
shot light-library 5 -tab library -demo YES
shot light-player 5 -tab library -demo YES -sheet player
shot light-player-square 5 -tab library -demo YES -sheet player -fullArt NO
shot light-settings 5 -tab settings -demo YES
shot light-accounts 5 -tab settings -page accounts -demo YES -accounts YES
shot light-audio 5 -tab settings -page audio -lossless YES
shot light-about 5 -tab settings -page about
shot light-diagnostics 7 -tab settings -page diagnostics -accounts YES
shot light-search-results 6 -tab search -search 'marlow vane'
shot light-search-album 7 -tab search -search 'marlow vane' -album YES
shot light-sync-expired 5 -tab sync -accounts YES
shot light-sync-choose 5 -tab sync -accounts YES -choose spotify
# Songs that wait, and how the listener sees why.
xcrun simctl ui "$PHONE" appearance dark
shot dark-search-metered 4 -tab search -search 'marlow vane' -pick 8 -metered YES
shot dark-album-metered 6 -tab search -search 'marlow vane' -album YES -metered YES
shot dark-sync-first-waiting 5 -tab sync -metered YES
shot dark-downloads-metered 5 -tab sync -page downloads -metered YES
shot dark-downloads-youtube 5 -tab sync -page downloads -youtube busy
shot dark-album-tidal 7 -tab search -search 'marlow vane' -album YES -lossless busy
shot dark-downloads-tidal 5 -tab sync -page downloads -lossless busy
shot dark-home-online 10 -tab home -accounts YES -connected YES -pretend YES -online YES -onlineExplained YES
shot dark-mode 6 -tab home -accounts YES -connected YES -pretend YES -online YES -sheet mode
shot dark-library-online 10 -tab library -accounts YES -connected YES -pretend YES -online YES -stream YES
shot dark-player-online 10 -tab library -accounts YES -connected YES -pretend YES -online YES -stream YES -sheet player
shot dark-playlist-online 9 -tab library -chip playlists -playlist 'Quiet Hours' -accounts YES -connected YES -pretend YES -online YES
shot dark-playlist-ordering 9 -tab library -chip playlists -playlist 'Quiet Hours' -accounts YES -connected YES -pretend YES -online YES -ordering YES
shot dark-playlist-filter 9 -tab library -chip playlists -playlist 'Quiet Hours' -accounts YES -connected YES -pretend YES -online YES -filter a
shot dark-search-online 6 -tab search -search 'marlow vane' -online YES
shot dark-search-album-online 7 -tab search -search 'marlow vane' -album YES -online YES
shot dark-moods 7 -tab search -moods YES -online YES
shot dark-mood 7 -tab search -moods YES -online YES -mood 'Chill'
shot dark-genre 7 -tab search -moods YES -online YES -mood 'Rock'
shot dark-settings-playback 5 -tab settings -page playback -online YES
shot dark-settings-storage 6 -tab settings -page storage -online YES
shot dark-audio-cellular 5 -tab settings -page audio -sheet cellular -lossless YES
shot dark-liked-places 12 -tab library -chip liked -accounts YES -connected YES -pretend YES -likes YES -demo YES
shot dark-player-classic 5 -tab library -demo YES -sheet player -fullArt NO -playerGlow classic -playerCentered YES
shot dark-settings-search 5 -tab settings -settingsQuery wifi
shot dark-hearts-too 6 -tab settings -page accounts -accounts YES -connected YES -heartsToo YES
shot dark-hearts-ask 6 -tab settings -page accounts -accounts YES -connected YES -heartsToo ask
shot dark-home-liked 12 -tab home -accounts YES -connected YES -pretend YES -likes YES
# Liked on Spotify only: they came first in the queue at this start.
shot dark-liked-service 12 -tab library -chip liked -accounts YES -connected YES -pretend YES
# Stash's own mixes.
shot dark-home-mixes-building 5 -tab home -demo YES -mixes slow -online YES
shot dark-home-mixes 12 -tab home -demo YES -mixes YES -online YES -home full
shot dark-home-mixes-offline 6 -tab home -demo YES -mixes YES
shot dark-mix 8 -tab home -demo YES -mixes YES -online YES -sheet mix
shot dark-mix-genre 8 -tab home -demo YES -mixes YES -online YES -sheet mixes
shot dark-mix-feel 8 -tab home -demo YES -mixes YES -online YES -sheet mixes -ask feel
shot dark-mix-when 8 -tab home -demo YES -mixes YES -online YES -sheet mixes -ask when
shot dark-mix-songs 8 -tab home -demo YES -mixes YES -online YES -sheet mixes -ask songs
shot dark-playlists-mixes 6 -tab library -chip playlists -demo YES -mixes YES
shot dark-settings-mixes 5 -tab settings -page storage -mixes YES
# Lyrics.
shot dark-player-lyrics-bar 6 -tab library -demo YES -sheet player -lyrics words
shot dark-lyrics-words 6 -tab library -demo YES -sheet player -lyrics words -reading YES
shot dark-lyrics-lines 6 -tab library -demo YES -sheet player -lyrics lines -reading YES
shot dark-lyrics-plain 6 -tab library -demo YES -sheet player -lyrics plain -reading YES
shot dark-lyrics-none 6 -tab library -demo YES -sheet player -lyrics none -reading YES
shot dark-lyrics-fails 6 -tab library -demo YES -sheet player -lyrics fails -reading YES
shot dark-lyrics-cover 6 -tab library -demo YES -sheet player -lyrics words -lyricsOnCover YES
shot dark-lyrics-offset 6 -tab library -demo YES -sheet player -lyrics words -reading YES -ask offset
# Radio.
shot dark-radio 9 -tab library -demo YES -online YES -radio sheet
shot dark-radio-adding 9 -tab library -demo YES -online YES -radio sheet -ask adding
shot dark-radio-player 9 -tab library -demo YES -online YES -radio YES -sheet player
shot dark-settings-radio 5 -tab settings -page playback -online YES -radio none
shot dark-settings-appearance 5 -tab settings -page appearance
shot dark-library-grey 4 -tab library -demo YES -pureBlack NO
shot dark-library-neutral 4 -tab library -demo YES -albumColours NO
shot dark-asks-for-light 4 -tab library -demo YES -theme light
shot dark-settings-crossfade 5 -tab settings -page playback -online YES -radio none -crossfade YES -crossfadeSeconds 8
# Your listening.
shot dark-home-listening 14 -tab home -demo YES -own YES -heard YES
shot dark-home-because 14 -tab home -demo YES -heard YES -because YES -online YES
shot dark-home-releases 14 -tab home -demo YES -heard YES -releases YES -online YES
shot dark-listening 9 -tab home -demo YES -page numbers -genres YES
# Recaps, one card after the other.
for card in 0 1 2 3 4 5 6 7 8 9 10 11 12; do shot dark-recap-$card 7 -tab home -demo YES -recap YES -card $card; done
shot dark-recap-answered 7 -tab home -demo YES -recap YES -card 5 -answered YES
# Those from Last.fm: while they are read, when they can't be, and the first card and the last.
shot dark-lastfm-reading 11 -tab home -demo YES -page numbers -scrobbling YES -recap lastfm -lastFm waits
shot dark-lastfm-fails 11 -tab home -demo YES -page numbers -scrobbling YES -recap lastfm -lastFm fails
for card in 0 12; do shot dark-lastfm-recap-$card 18 -tab home -demo YES -page numbers -scrobbling YES -recap lastfm -card $card; done
shot dark-top-songs 7 -tab home -demo YES -page top
shot dark-top-artists 7 -tab home -demo YES -page top -list Artists
shot dark-top-genres 7 -tab home -demo YES -page top -list Genres
shot dark-history 7 -tab home -demo YES -page plays
shot dark-history-calendar 7 -tab home -demo YES -page plays -sheet calendar
shot dark-settings-history 7 -tab settings -page storage -sheet history
shot dark-settings-backup 6 -tab settings -page storage -sheet backup
shot dark-settings-restore 9 -tab settings -page storage -demo YES -sheet restore
shot dark-settings-autobackup 8 -tab settings -page storage -autobackup YES
shot dark-settings-autobackup-gone 8 -tab settings -page storage -autobackup gone
shot dark-settings-autobackup-often 6 -tab settings -page storage -sheet autobackup
shot dark-settings-history-days 8 -tab settings -page storage -sheet history -ask days
shot dark-settings-history-paused 7 -tab settings -page storage -sheet history -historyPaused YES
shot dark-history-paused 7 -tab home -demo YES -page plays -historyPaused YES
# What a song's menu leads to: a page found online, the library's own while Offline, and Share.
shot dark-view-artist 8 -tab library -demo YES -online YES -view artist
shot dark-view-album 8 -tab library -demo YES -view album
shot dark-share 7 -tab library -demo YES -sheet player -share YES
# Edit details: as the song came, with other covers to choose from, and once it was changed.
shot dark-edit-details 7 -tab library -demo YES -edit YES
shot dark-edit-details-covers 8 -tab library -demo YES -edit YES -ask covers
shot dark-edit-details-done 7 -tab library -demo YES -edit done
shot dark-edited-player 6 -tab library -demo YES -sheet player
# Several songs picked at once.
shot dark-library-picked 6 -tab library -demo YES -select 3
shot dark-library-picked-online 7 -tab library -demo YES -online YES -pretend YES -select 40
# Scrobbling.
shot dark-accounts-scrobbling-new 5 -tab settings -page accounts -scrobbling new
shot dark-accounts-scrobbling-approve 5 -tab settings -page accounts -scrobbling approve
shot dark-accounts-scrobbling 5 -tab settings -page accounts -scrobbling YES -accounts YES -connected YES -weekly YES
shot dark-accounts-weekly-none 5 -tab settings -page accounts -scrobbling YES -accounts YES -connected YES -weekly none
shot dark-link-paste 5 -tab library -demo YES -sheet link -paste "Listen to this https://open.spotify.com/playlist/0000000000000000000000"
shot dark-link-paste-wrong 5 -tab library -demo YES -sheet link -paste "https://example.com/x"
shot dark-link-playlist 7 -tab library -demo YES -link https://open.spotify.com/playlist/0000000000000000000000
shot dark-link-long 7 -tab library -demo YES -link https://open.spotify.com/playlist/A000000000000000000000
shot dark-link-album-added 7 -tab library -demo YES -link https://open.spotify.com/album/0000000000000000000000 -adds YES
shot dark-link-song 7 -tab library -demo YES -link https://www.deezer.com/track/7
# Mixes shared by link, on both sides.
shot dark-link-stash-song 7 -tab library -demo YES -link https://stashfm.app/t/Pretend2
shot dark-shared-mix 7 -tab library -demo YES -link https://stashfm.app/m/Pretend1
shot dark-shared-mix-over 6 -tab library -demo YES -link https://stashfm.app/m/Pretend0
shot dark-shared-mix-followed 8 -tab library -demo YES -link https://stashfm.app/m/Pretend1 -follows YES
shot dark-share-mix 7 -tab library -chip playlists -demo YES -own YES -sharemix new
shot dark-share-mix-link 7 -tab library -chip playlists -demo YES -own YES -sharemix YES
shot dark-share-mix-youtube 8 -tab library -chip playlists -demo YES -own YES -sharemix YES -copies YES -accounts YES -connected YES
shot dark-list-songs 7 -tab library -demo YES -list songs
shot dark-list-links 6 -tab library -demo YES -list links
shot dark-list-none 6 -tab library -demo YES -list none
shot dark-link-private 6 -tab library -demo YES -link https://open.spotify.com/playlist/B000000000000000000000
shot dark-accounts-listenbrainz 5 -tab settings -page accounts -scrobbling new -sheet listenbrainz
xcrun simctl ui "$PHONE" appearance light
shot light-lyrics-words 6 -tab library -demo YES -sheet player -lyrics words -reading YES
shot light-lyrics-cover 6 -tab library -demo YES -sheet player -lyrics lines -lyricsOnCover YES
shot light-home-mixes 7 -tab home -demo YES -mixes YES -online YES
shot light-edit-details 7 -tab library -demo YES -edit YES
shot light-home-listening 7 -tab home -demo YES
shot light-listening 7 -tab home -demo YES -page numbers
shot light-history 7 -tab home -demo YES -page plays
shot light-mix-genre 8 -tab home -demo YES -mixes YES -online YES -sheet mixes
# The sleep timer.
xcrun simctl ui "$PHONE" appearance dark
shot dark-player-sleep 6 -tab library -demo YES -sheet player -sleep 65
shot dark-sleep 6 -tab library -demo YES -sheet player -sleep 65 -ask sleep
shot dark-lyrics-sleep 6 -tab library -demo YES -sheet player -sleep 65 -lyrics words -reading YES
shot dark-speed 6 -tab library -demo YES -sheet player -ask speed
shot dark-speed-tuned 7 -tab library -demo YES -sheet player -ask speed -tuning 432
shot dark-settings-tuning 6 -tab settings -page audio -sheet tuning
shot dark-settings-tuning-custom 6 -tab settings -page audio -sheet tuning -tuning 431.5
shot dark-albums 10 -tab library -chip albums -accounts YES -connected YES -pretend YES -online YES
shot dark-better-match 10 -tab library -accounts YES -connected YES -pretend YES -online YES -stream YES -sheet player -ask match
shot dark-sound 6 -tab library -demo YES -sheet player -ask sound -look bright
shot dark-sound-off 6 -tab library -demo YES -sheet player -ask sound
shot dark-boost 7 -tab settings -page audio -sheet boost -volumeBoost 6
shot dark-boost-off 7 -tab settings -page audio -sheet boost
shot dark-audio-output 6 -tab settings -page audio -at end -volumeBoost 6 -loudnessStreams YES
shot dark-audio-uneven 6 -tab settings -page audio -at end -loudness NO -loudnessStreams YES
shot dark-settings-headphones 6 -tab settings -page playback -online YES -at end -headphonesResume YES
shot dark-player-buttons 6 -tab library -demo YES -online YES -sheet player -playerPins "(radio, lyrics, queue, save, sound)" -playerTitleButton speed -look bright
shot dark-player-no-buttons 6 -tab library -demo YES -sheet player -playerPins "()" -playerTitleButton none
shot dark-player-pinning 6 -tab library -demo YES -online YES -sheet player -ask buttons
shot dark-player-pinning-full 6 -tab library -demo YES -sheet player -ask buttons -playerPins "(radio, lyrics, queue, save, quality)"
shot dark-player-quality 6 -tab library -demo YES -online YES -sheet player -ask quality
# Listening together: one's own session, a friend's, and what the room opens.
shot dark-session 9 -tab library -demo YES -sheet player -session host
shot dark-session-up 10 -tab library -demo YES -sheet player -session host -ask up
shot dark-session-guest 9 -tab library -demo YES -sheet player -session guest
shot dark-session-guest-up 10 -tab library -demo YES -sheet player -session guest -ask up
shot dark-session-empty 8 -tab library -session empty -sheet player
shot dark-session-start 7 -tab library -demo YES -sheet player -session start
shot dark-session-code 7 -tab library -demo YES -sheet player -session start -ask code
shot dark-session-join 7 -tab library -demo YES -session join
shot dark-session-invite 9 -tab library -demo YES -sheet player -session alone -ask invite
shot dark-session-guests 9 -tab library -demo YES -sheet player -session host -ask guests
shot dark-session-everyone 9 -tab library -demo YES -sheet player -session host -ask everyone
shot dark-session-next 9 -tab library -demo YES -sheet player -session host -ask upNext
shot dark-session-add 9 -tab library -demo YES -sheet player -session guest -ask add
shot dark-session-public 9 -tab library -demo YES -community YES -sheet player -session public
shot dark-session-public-up 10 -tab library -demo YES -community YES -sheet player -session public -ask up
shot dark-session-public-add 9 -tab library -demo YES -community YES -sheet player -session public -ask add
shot dark-session-public-about 9 -tab library -demo YES -community YES -sheet player -session public -ask about
shot dark-session-public-deck 9 -tab library -demo YES -community YES -sheet player -session decks -ask deck
shot dark-session-air 9 -tab library -demo YES -community YES -sheet player -session air
shot dark-session-air-up 10 -tab library -demo YES -community YES -sheet player -session air -ask up
shot dark-session-air-requests 9 -tab library -demo YES -community YES -sheet player -session air -ask requests
shot dark-session-air-everyone 9 -tab library -demo YES -community YES -sheet player -session air -ask everyone
shot dark-session-air-all 11 -tab library -demo YES -community YES -sheet player -session air -ask all
shot dark-session-air-end 9 -tab library -demo YES -community YES -sheet player -session air -ask end
shot dark-session-public-start 8 -tab library -demo YES -community YES -sheet player -session start -ask public
shot dark-session-golive 8 -tab library -demo YES -community YES -session golive
shot dark-session-recap 8 -tab library -demo YES -community YES -session recap
shot dark-session-leave 9 -tab library -demo YES -sheet player -session host -ask leave
shot dark-session-mini 9 -tab library -demo YES -session host
shot light-boost 7 -tab settings -page audio -sheet boost -volumeBoost 6
shot light-sound 6 -tab settings -page audio -sheet sound -lossless YES -look quiet
# The listener's own playlists.
xcrun simctl ui "$PHONE" appearance dark
shot dark-save 7 -tab library -demo YES -own save
shot dark-playlists-own 6 -tab library -chip playlists -demo YES -own YES
shot dark-playlist-own 6 -tab library -chip playlists -demo YES -own YES -playlist 'Late Drives'
shot dark-playlist-own-empty 6 -tab library -chip playlists -demo YES -own YES -playlist 'Sunday Morning'
shot dark-home-own 6 -tab home -demo YES -own YES
xcrun simctl ui "$PHONE" appearance light
shot light-save 7 -tab library -demo YES -own save
shot light-playlist-own 6 -tab library -chip playlists -demo YES -own YES -playlist 'Late Drives'
shot light-session-up 10 -tab library -demo YES -sheet player -session host -ask up
shot light-session-start 7 -tab library -demo YES -sheet player -session start
shot light-shared-mix 7 -tab library -demo YES -link https://stashfm.app/m/Pretend1
shot light-share-mix 7 -tab library -chip playlists -demo YES -own YES -sharemix new
# "Delete & Block", and the songs that stay out. These come late: what is blocked stays so.
xcrun simctl ui "$PHONE" appearance dark
shot dark-blocked-none 6 -tab sync -accounts YES -connected YES -page blocked
shot dark-delete-songs 7 -tab library -demo YES -select 3 -ask delete
shot dark-blocked 9 -tab sync -accounts YES -connected YES -pretend YES -block YES -page blocked
shot dark-sync-history-blocked 6 -tab sync -accounts YES -connected YES -page history
shot dark-sync-refresh 6 -tab sync -accounts YES -connected YES -page history -ask refresh
xcrun simctl ui "$PHONE" appearance light
shot light-blocked 6 -tab sync -accounts YES -connected YES -page blocked
shot light-after-restart 5 -tab library
# A start that can't read its files, as before the first unlock of a phone that was turned off. The same start has them once it is shown again.
DB="$DATA/Library/Application Support/Stash/library.db"
chmod 000 "$DB"
shot light-locked 3 -tab library
xcrun simctl launch "$PHONE" com.apple.Preferences > /dev/null; sleep 2
chmod 644 "$DB"
xcrun simctl launch "$PHONE" $ID > /dev/null; sleep 4
xcrun simctl io "$PHONE" screenshot "$OUT/light-unlocked.png" 2> /dev/null
# Stash as people get it: without the parts that wait, whatever was set.
xcrun simctl ui "$PHONE" appearance dark
EVERYTHING=NO
shot dark-released-home 9 -tab home -demo YES -community YES -invite YES
shot dark-released-home-layout 5 -tab settings -page appearance -sheet layout -demo YES
shot dark-released-pinning 6 -tab library -demo YES -online YES -sheet player -ask buttons
shot dark-released-audio 6 -tab settings -page audio -lossless YES
shot dark-released-accounts 6 -tab settings -page accounts -accounts YES -connected YES
shot dark-released-link 5 -tab library -demo YES -sheet link -paste "https://stashfm.app/m/Pretend1"
shot dark-released-search 5 -tab settings -settingsQuery like
ls -l "$OUT"
