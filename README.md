# Stash for iPhone

A native Swift port of [Stash for Android](https://github.com/rawnaldclark/Stash): search for music, bring your Spotify and YouTube Music playlists along, download the songs and play them offline.

What works and what isn't there yet is on the [Releases](https://github.com/rawnaldclark/stash-ios/releases) page.

## Install

You need an iPhone with iOS 17 or newer. Stash isn't in the App Store: you put it on your iPhone yourself, signed with your own Apple ID.

- **With a PC or Mac:** download the `.ipa` from the newest release and install it with [Sideloadly](https://sideloadly.io). The steps are in the release's notes.
- **If you already use AltStore Classic or SideStore:** add this source there: `https://raw.githubusercontent.com/rawnaldclark/stash-ios/main/source.json`

With a free Apple ID, Stash stops opening after 7 days. Install it again with the same Apple ID, without deleting it first, or refresh it in AltStore or SideStore, and your music stays.

## Build it yourself

On a Mac: `brew install xcodegen && xcodegen generate && open Stash.xcodeproj`. What is done, and what comes next: [docs/PLAN.md](docs/PLAN.md).

## Legal disclaimer

Stash is an independent, unofficial project. It is **not affiliated with, endorsed by, or sponsored by Spotify, YouTube, Google, Qobuz, Tidal, Apple, Deezer, Discord, Last.fm, ListenBrainz, MusicBrainz, JioSaavn, KuGou, LRCLIB, or any other service it connects to.** Third-party names and logos here are used only to identify the services they belong to, and all trademarks belong to their respective owners.

Stash is a tool for managing your own music library. You're responsible for complying with the Terms of Service of any music service you use Stash with. Downloading copyrighted content without a license may be illegal in your jurisdiction. The Stash project accepts no responsibility for misuse.

### Takedown and abuse reports

Rights holders, service operators, and anyone else with a takedown or abuse report: email **[legal@stashfm.app](mailto:legal@stashfm.app)**, which reaches the maintainer directly. You can also open an issue on [GitHub Issues](https://github.com/rawnaldclark/Stash/issues) or, if the report shouldn't be public, file a [private security advisory](https://github.com/rawnaldclark/Stash/security/advisories/new). Reports are read, and a source can be removed from the app in a release.

---

## License

Copyright © 2026 Rawnald Clark

Stash is free software: you can redistribute it and/or modify it under the terms of the [GNU General Public License](LICENSE), either version 3 of the License, or (at your option) any later version.

This program is distributed in the hope that it will be useful, but **WITHOUT ANY WARRANTY**; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the LICENSE file for the full text.
