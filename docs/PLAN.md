# Stash for iPhone

The Android app, rebuilt in Swift: the same screens, names and look. Each screen is written from its Kotlin source in
`rawnaldclark/Stash`; where the two differ, Android is right unless iOS can't do it.

- `StashKit/` is everything that isn't a screen (models, services, matching, library). Plain Swift, tested on Linux.
- `App/` is SwiftUI and what only exists on iOS (playback, background work, Keychain).

## The first version: connect, sync, download, play offline

1. **Frame (done).** Theme, fonts, icons, the five tabs, CI with screenshots. *Done when CI is green.*
2. **Library and playback (done).** The database, importing audio files, Library, the mini player, Now Playing, the queue, shuffle,
   the lock screen, background audio. Useful alone, and it proves the audio engine before anything depends on it.
3. **Connect (built).** Spotify and YouTube Music sign-in, logins in the Keychain. Both signed in with a real account on a real iPhone on December 29, 2026.
4. **Sync (built).** Playlists, mixes and liked songs; the Sync tab; stacking mixes, undo.
5. **Download (built).** Matching, Stash's Tidal (FLAC or AAC), YouTube's AAC, tagging, the queue and its page.
6. **Search and Home (built).** Search: YouTube Music's songs, artists and albums, each to download. Home: the playlists kept on the phone, Liked Songs, and the services' mixes on Android's rails.
7. **About & Help (built).** The version and the licences; a log of what Stash did, a report the listener reads before sharing it, and crash reports from iOS. The log
   never holds names, passwords or the addresses of Stash's own servers.

## The second version: the core

1. **Streaming (built).** Any song plays at once, from Stash's Tidal first and YouTube second. Online and Offline, streaming on mobile data, streaming quality, the song cache.
   *Still to prove: a real song on a real iPhone. The tests play made-up sound.*
2. **Plays with their date (built).** A play counts after half the song, at least 30 seconds and at most 4 minutes. Mixes and scrobbling read them.
3. **Daily Discover and Stash Mixes (built).** Home, the mix builder, the Library's playlists. They ask Last.fm, so a build needs the values below.
4. **Lyrics (built).** Word by word and line by line, from the sites Android asks (not Spicy Lyrics, which needs a key of its own); "Adjust sync"; the live line on the cover.
5. **Scrobbling (built).** Last.fm (plays, now playing, hearts) and ListenBrainz (plays, now playing). Last.fm needs the values below. *Still to prove: a real account.*

## After 0.2.0

1. **Playlists made in Stash (built).** Make, rename and remove one; "Save to Playlist" in every song's menu, in Search and in the player. Unlike on Android, taking a song out of one
   never deletes its file, and songs can't be saved to a service's playlist: the next sync would take them out again.
2. **Sleep timer (built).** The moon beside the song's title: after a time, or at the end of the song. The music goes quiet over seven seconds, then pauses.
3. **Playback speed (built).** In the player's menu: from 0.1 to 4 times, at the same pitch, until Stash is closed. At the normal speed the sound goes through the same engine as before.
4. **The equalizer (built).** Android's Sound sheet, from the player's menu and Settings › Audio & Quality: ten bands on a curve you drag, Bass, Treble, looks of your own, Hold to compare.
   The same settings and math as in Stash's other apps, played by iOS's own filters with Android's limiter behind them. Off, the sound doesn't pass through any of it.
5. **Radio (built).** "Start radio" from a song, an artist or a playlist, or from up to eight things together, on Android's sheet: Close, Mixed or Far out, with the first songs shown
   before it starts. Autoplay radio goes on where a queue ends. Stash's own radio only: not Stash Classic, nor YouTube Music's.
6. **Your listening (built).** On Home from the first play on: the albums, playlists and songs heard last, the last 7 days, the top songs and History. Its page has the time listened, the top artists,
   songs, albums and genres, when you listen, and streaks. History can be searched and jumps to a day, and what is in it can be taken out. Settings › Library & Storage pauses or clears it.
7. **View Artist, View Album and Share (built).** In every song's menu, and a tap on the names in the player. The page is looked up on YouTube Music, as on Android, and is the library's own when
   nothing is found or Stash is Offline. Share gives Stash's short link, the services' links, or just the song's name.
8. **Crossfade (built).** Settings › Playback: the last 1 to 12 seconds of a song blend into the next. Skips still cut, very short songs stay whole, and with the sleep timer set to the end of
   the song nothing fades in. Off, songs follow each other as before, without a gap.
9. **Picking several songs (built).** Holding a song in the Library, in a playlist or on an artist's, an album's or a mix's page picks it, and a tap picks more: add them to the queue or to a
   playlist, download or delete them, or play them next. A song's own menu is on the dots beside it.
10. **Full art (built).** On at first, as on Android: the player's cover across the whole width, melting into its own colour behind the controls. The button beside the dots brings the square back;
    Settings › Appearance has its zoom, its drift and what it melts into. The album's back and inside pages, which take turns on Android, aren't there yet. In the light look the clock at the
    top of the screen stays dark.
11. **Theme (built).** Settings › Appearance: dark, light or as the phone is; pure black in the dark, on at first as on Android; and album colours, or a neutral app with only the player in them.
12. **Loudness normalization (built).** Settings › Audio & Quality, on at first as on Android: every song on this phone is brought to -14 LUFS, by the same rules. Songs are measured one at a time
    while the phone charges, and a song that plays before that is measured then, for the next time. What streams
    plays as loud as it is, unless "Even out streamed songs" is on (42).
13. **Moods and genres (built).** Search before anything is typed: YouTube Music's own tiles, and a page for each with its songs, playlists and albums. Read once a day, and never while
    Offline; a tile's two covers are read only when it is looked at, and never on mobile data with Data saver. Settings › Appearance has the switch.
14. **Because you like (built).** Online, Home has up to three rows, each begun by a song that was played a lot or liked lately: what YouTube Music relates to it, mostly songs that weren't
    heard yet. Made anew each day, or after four songs. Android's rule and numbers, which follow Mochy Music's.
15. **New from your artists (built).** Online, below those rows: this year's and last year's albums and singles of the ten artists heard most. Made once a day; each opens its page, and a
    long press plays or queues it. Android's rule and numbers.
16. **Recaps (built).** A month or a year told card by card, from 20 plays on, opened from Home and from Your listening, where all there have been are kept: the time, the genres, the artists, a
    question, the songs, when, the streak, what was new, and a last card that plays the top songs or saves them as a playlist. A song plays under each card, YouTube's when it isn't on this
    phone, and none of it counts as listening. Every card can be shared as a picture. Android's cards, words and numbers.

17. **Recaps from Last.fm (built).** For a connected account Your listening also has "On Last.fm": the last twelve months and up to ten years of everything that was scrobbled there, told by the
    same cards and marked as Last.fm's wherever they are shown. It is kept apart from Stash's own listening. Months are read a page at a time, a few questions a second at most, and kept
    until the account is disconnected.

18. **The player's own buttons (built).** Up to five of the menu's rows can stand in the player's top bar, and one beside the title: "Customize top bar", last in the player's menu, and
    Settings › Appearance. On a narrow screen the last pins wait in the menu; the queue keeps the far right. New in the menu are Lyrics, Queue and Streaming quality, whose sheet has the
    streaming switches of the settings.

19. **Add from a link (built).** Library's "+": a pasted link to a playlist, an album or a song at Spotify, YouTube Music or Deezer, or to a ListenBrainz playlist, shows what it has, and Add to library
    makes it one of the listener's own playlists, kept on the phone when Download is on. Pasted again it adds what is new. Nothing needs an account, but for Spotify playlists of more than a
    hundred songs. ListenBrainz's card has Weekly Jams and Weekly Exploration, opened the same way. Tidal's and SoundCloud's links, and links shared from another app, aren't there yet.

20. **Backup (built).** Settings › Library & Storage: one file with the songs, playlists, likes, history, mixes and settings, or only some of that, saved wherever the listener wants. It never holds audio
    files, sign-ins or whose accounts were connected. It comes back by adding what is missing, or by replacing; an audio file on this phone is never taken away. Songs that were downloaded then
    download again, and no play is scrobbled twice. Automatic
    backups go to a folder the listener picks, every day or every week, when Stash is opened or syncs by itself; the newest seven stay. Reading an Android backup isn't there yet.

21. **Playlist files (built).** Library's "+" has "Import a playlist file": spreadsheets from Exportify, TuneMyMusic and Soundiiz, Apple Music's exported text, M3U, PLS and XSPF from players, and
    plain "Artist - Title" lists. It opens the page a link does. A playlist's and a mix's menu have "Save as text file". A song's ISRC isn't kept: nothing here looks for songs by it.

22. **A playlist's own order (built).** A playlist's page has a sort of its own, "Edit order" with a handle on each song, and "Filter tracks". The listener's order stays through every sync: songs that
    come later stand last, and "Use Spotify order" goes back. Not there: an order for mixes.
23. **Blocked songs (built).** Deleting a song, or several, also offers "Delete & Block": the song goes with its file and stays out of every sync, mix, radio station, row on Home, link and playlist file
    until it is unblocked, in the Sync tab under History. A song that streams can go this way too. As on Android a block is for the song, whichever service brings it and whatever stands in
    brackets behind its name; another version that the listener holds keeps its file and is hidden until then. A file that is added by hand unblocks its song. Backups carry the list.
24. **The Library's sorts and filters (built).** Each list has a sort of its own, with only what its rows have: songs also by the last play, file size and genre, artists by most songs, plays or total length,
    albums and playlists by most songs. Songs can show only YouTube, Spotify, FLAC (also of one sample rate), what isn't FLAC and, Online, what is downloaded or isn't. An artist's page has a sort too, and
    artists with one song are folded away. Not there: "In your library" for artists, since the iPhone lists no songs beyond the library.
25. **Edit Home (built).** The end of Home, and Settings › Appearance › Home layout: each part of Home has a switch and a handle. Your listening stands above the playlists now, as on Android. Made for you and
    Mood & decades bring other mixes to the front each midnight, every 3 days, weekly or never, and mixes that were hardly played can come first. "Reorder cards" is in the menu of the big cards, and
    Stash can open on Library or Search. Not there: what Android has on Home that the iPhone doesn't (new releases and top albums, the record). "Show Liked Songs on
    Home" starts on, since it was always there on the iPhone.
26. **Refresh or Accumulate (built).** Sync tab › History, under "Your playlists": for each service, whether a song that was removed from a playlist or from Liked Songs there goes here too. It starts with
    Accumulate, as on Android; before, the iPhone always removed it. A song that stays keeps its place. Once every service that counts is on Refresh, a sync also deletes downloads that no playlist or mix
    has any more, but never a liked song, one that was picked by hand, a file the listener added, or what plays now. Mixes keep their own Stack switch.
27. **Tuning (built).** Settings › Audio & Quality › Output, and in the sheet with the speeds: everything that plays is brought to another concert pitch, from 392 to 494 Hz, at the same speed. Each song is
    moved from the pitch it was recorded at, which is measured from its sound with Android's own method: while the phone charges, and as it plays. A song that nobody has measured waits up to 0.6 seconds for
    a reading of twenty seconds of it, and holds what it began with to its end. While two songs fade into each other each keeps its own shift. The shift itself is Apple's time-pitch unit, where Android has
    Signalsmith Stretch. Different: a song that streams is measured from its first minute, for its next play, and not from a piece fetched beforehand; what leaves Stash is measured only while the sheet is
    open; and where two songs with different pitches of their own follow without a gap, the shift may change a few hundredths of a second beside the join.
28. **Find a better match** (`StashKit/Versions.swift`, `App/Player/BetterMatch.swift`): the first row of the player's menu for a song that streams. It lists the
   versions that YouTube Music's songs and videos have, with how far each is from the song's length, a listen to each on `RecapMusic`'s own engine, and a
   search. A pick plays in the song's place from where it is (`Player.play(version:of:)`), for as long as that queue; the library keeps its match.
29. **Songs to Review** (`StashKit/Review.swift`, `App/Downloads/Review.swift`): the songs that weren't found, and the downloads that were flagged as wrong in
   the player. Resync looks for all of them again, a tap opens a search under one. The video that is picked stays with the song (`songs.picked`), for its download
   and its stream. A flagged song's file is replaced in its place once the new one is here (`Downloads.swap`).
   "Find in FLAC" in the same dialog puts the song's FLAC from Stash's Tidal in the place of its file, if there is one, whatever downloads are to be otherwise.
   Resync looks for a flagged song on its own album first.
30. **Saved albums** (`StashKit/SavedAlbums.swift`): a sync lists the albums that are saved on Spotify and YouTube Music, and Save on an album's page in Search
   keeps one in Stash, as a link does. Library › Albums has these alone, one card for all copies of an album; songs that only name the same album are none, as on
   Android. Online their songs are read, 200 albums a sync; Offline only those that are kept, and the card shows once every song is here. An album from a service
   that is removed here stays away. Not here: Android's re-reading of an album after 90 days.
31. **Favorite mixes, and playlists in the listener's order** (`StashKit/Pins.swift`): a press and hold on a mix on Home has Favorite, which puts it first in its rail whoever's turn it is,
   and Hide from Home; on a playlist it has Play All and Remove from Home. In the Library the same press also has Pin Playlist, which keeps a playlist at the top there, Show on Home and
   Add to Queue. Other than on Android, whose "Your playlists" has only what was put there, the iPhone's goes on with the other playlists after those.
32. **Share mix** (`StashKit/SharedMixes.swift`, `App/Library/ShareMix.swift`): any playlist or Stash Mix gets a link on stashfm.app, as on Android. What goes there is its name, the listener's if they give one,
   its songs' names, lengths and ids at the services, and four covers. What changes is sent half a minute later, after a sync and when Stash is opened, until the listener stops sharing it or removes the
   playlist. Opened, a link has Play, Follow and Save a copy. A followed mix is a playlist of the service `shared`: nobody but its owner changes it, and it is looked at every six hours and after a sync. When
   its owner stops, it becomes the listener's own. The key that a change is allowed with is in the library, and so in a backup.
   Other than on Android a link is opened with Add from a link: iOS lets only an app of a paid developer account open a website's links by itself. Stash's links to one song open there too.
   A followed mix's songs on this phone stay when it is left.
   The same sheet has **Add to YouTube Music** (`StashKit/AddToYouTube.swift`), for whoever is signed in there: a private playlist of the same name in their own library. A song that is known by its video
   keeps that one, any other is looked for signed out, and what isn't found is listed. A sync leaves the new playlist out while the one it was made from is in Stash.
33. **Community** (`StashKit/Community.swift`, `CommunityLists.swift`, `App/Community/`): off until the listener turns it on, in Edit Home or from a card that Home shows once, and until then nothing is asked.
   On Home it is the front row: the cover of one post fills it, a sentence says who made what, it plays there, and three more wait under it. Its page has everything in one chart, new ones, and the
   listener's own; a post's page has its songs as they were posted, to play, shuffle, copy or like. A vote needs half a minute of listening, which the app counts and tells the server before the vote.
   Post to Community is in every song's menu, among the player's buttons, in Share mix and in Community itself; one look at what everyone will see comes first. One's own post can be taken down.
   The listener is a random key in the Keychain, made with the first vote or post. It isn't in a backup, and a phone that Stash is installed on anew is somebody new, as on Android.
34. **Sessions** (`StashKit/Room.swift`, `RoomLine.swift`, `RoomSession.swift`, `App/Sessions/`): several phones hear the same song at the same moment, iPhones and Android phones alike, over Android's own server and in its words. The room
    says what plays and when by its own clock; `RoomSession` keeps the phone at that spot, and `Player` hands its buttons to it while its own queue waits. A private one takes whoever has the code or the link, ten people at the most.
    iOS opens the link in Safari, not in Stash (that takes a paid account's signature), so one joins with the code or pastes the link under "+". The screenshots and tests use `PretendRoom`; none of them opens a real one.
    Public ones are part of Community (`Stations.swift`, `OnAir.swift`): stations that are on the air stand in Front row and in the Live list, and anyone tunes in. The listener's own (`YourStationPage.swift`) takes requests, has co-hosts, and opens its decks to four listeners who take turns.
    It goes on the air when they say so, or by itself with their music (`AutoLive.swift`, `SelfLive.swift`): never while Offline, and never out of another session. What a public session was stays on the phone for a week (`SessionRecap.swift`).
35. **The cover in hand** (`StashKit/CoverHand.swift`, `AlbumBack.swift`, `App/Player/CoverInHand.swift`, `AlbumPages.swift`): a swipe on the player's cover skips, two taps on a side seek ten seconds, two fingers hold it closer, and one tap turns it over to the album's back.
    With the back up a swipe goes through what is inside: a booklet, a gatefold, an inner sleeve. The scans are the Cover Art Archive's, found through MusicBrainz while Stash is on the screen, and never on mobile data under Data saver. "Cycle album art" has the pages take turns by themselves, under Full art too.
    Android fills what the archive lacks from Discogs. That needs a key, so it goes through a server of Stash's own; the iPhone app doesn't ask it yet.
36. **Long lists** (`App/Library/JumpToPlaying.swift`): while the playing song is out of sight in a list that has it, a small pill at the top points to it and goes there. An artist's page can be searched, as a playlist's can, and holding an artist or an album in the Library plays it, queues it, or takes it away.
37. **A picture of one's own, and likes by place** (`OwnPictures.swift`): a playlist made in Stash takes a picture from Photos as its cover, which is kept as a square of 512 among the covers, and gives it back on Remove Image. The Liked list has All, Stash, Spotify and YouTube to choose from, once there are likes from more than one of them.
38. **The player's look** (`PlayerLook.swift`): Appearance has Ambient motion with its two glows, and the title in the middle or at the left. The glow stands still in Low Power Mode, as with Reduce Motion.
39. **Search in Settings, and the queue's own words** (`SettingsSearch.swift`): every setting is found by its name and by other words for it, and its page opens. The queue says what it plays from and how far it is, and a song that is swiped out of it can be put back.
40. **Likes on Spotify and YouTube Music too** (`LikesElsewhere.swift`, `HeartsElsewhere.swift`): off until the listener turns it on for a service, after a word about what it uses. A heart then goes there as well, from that moment on, and waits when there is no connection. A song that isn't found there is named under the switch. A like that was there before is never taken back.
41. **Edit details** (`SongEdits.swift`, `EditSongSheet.swift`): a song takes other names and another cover, from Photos or from YouTube Music's own for the same song. Only this phone's lists wear them: a sync, a radio, the words, a block, and a like or a playlist on another service go by the names it came with. A file that came without any is looked up by the listener's. Android can write them into the file for other players; on an iPhone no other player can open Stash's files, so that switch isn't here.
42. **AirPlay, and three settings from Android.** The player's bar has an AirPlay button from the start, and the menu has it when it isn't pinned; it is lit while the sound goes to a speaker. The list is Apple's.
    *Resume when headphones reconnect* (Settings › Playback, `App/Player/Headphones.swift`): off at first. Music that unplugging paused goes on when headphones are back within five minutes, unless anything else
    happened to it meanwhile. iOS puts an app to sleep that plays nothing, so for those minutes Stash's engine runs on, silent, and the lock screen may take it for playing.
    *Even out streamed songs* (Settings › Audio & Quality): off at first, and a part of loudness normalization. YouTube and Tidal say how loud their songs are (`Loudness.stated`). YouTube gives no peak, so its
    songs are only turned down. A song that an earlier version kept whole has no such word until it is fetched again.
    *Volume boost* (there, and in the Sound sheet): up to 10 dB more than the phone's highest volume, with the equalizer on or off. It sits in `Limiter`, right in front of the limiting.

**Built, and held back until it was tried on a real iPhone:** Share mix with Add to YouTube Music, Community, private sessions, Likes on Spotify and YouTube Music too, and
Loudness normalization from the start were tried on December 30 and 31 (iPhone 13 Pro, iOS 18.7.1) and are in 0.2.0. The quick check for Stash's Tidal waits for the server. `App/Included.swift` has a line for each: true puts it in.
The tests and the pictures always run with all of it, and so does a debug build that is started with `-everything YES`.

Later: Stash Bot, the Stash account, more accounts and sources, translations, the widget. In lyrics: picking lines to copy, words saved beside the song's file, looking through the whole
library.

**Before Stash's Tidal asks every phone for a pass:** Android gets one by itself, or through a quick check on a page. The iPhone can only do the second (built): Settings › Audio & Quality offers
it once the server gives the check's page. The server has to take `"app": "ios"` with the solved check first; without that the card says "The check didn't go through."

### What a build is given

Secrets of the repository, which `ci.yml` hands to the build. Without one, what needs it is left out; nothing else changes.

- `LASTFM_API_KEY`, `LASTFM_API_SECRET`: mixes, and connecting a Last.fm account. The same values as Android's.
- `LASTFM_PROXY_URL`: Stash's own server, which keeps Last.fm's answers for everybody.

## Getting a release out

1. Merge into `main`. Its build leaves `Stash-unsigned.ipa`, numbered by the run, and the symbols that read its crash reports.
   Take it from that build only, never "the newest file of that name": builds of other people's pull requests land in the same list.
   `gh run list -w CI -b main -e push -s success -L 1` names the run.
   Raise `MARKETING_VERSION` in `project.yml` for every release: SideStore only offers a version with a higher number.
2. Put the .ipa in a release on GitHub, and list it for AltStore and SideStore in `source.json` on `main`, which is the address people add:
   `python3 scripts/altstore_source.py Stash-unsigned.ipa <its address> <what is new, a text file> source.json`. The version, the build
   number and every permission are read from the app, because AltStore refuses one that says anything else than its source.
3. People add the source's address in AltStore or SideStore and install Stash from it. The tool signs it with their own Apple ID, again every
   week, and offers the next version by itself.

## Known differences from Android

- **No yt-dlp.** Android runs it through Python; iOS doesn't allow running another program. YouTube audio needs a Swift path.
- **Background work is rationed.** iOS decides when a sync may run; downloads must use background URL sessions.
- **FLAC plays natively; Opus and WebM don't** without a bundled decoder.
- **Only what you keep, while Offline.** Stash starts Offline, as on Android: a playlist shows in Library once it is saved. Online, all of them do.
- **Installing.** An unsigned build must be signed by a sideloading tool, or with an Apple Developer account. The App Store
  would probably refuse the YouTube and Tidal parts.
