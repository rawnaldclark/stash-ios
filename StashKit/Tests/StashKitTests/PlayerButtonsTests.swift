import XCTest
@testable import StashKit

/// What the player's top bar has and what its menu: from Android's NowPlayingActionsTest.
final class PlayerButtonsTests: XCTestCase {
    private let now = PlayerBar.Now(), usual = PlayerAction.usualPins

    func testTheUsualBar() {
        let bar = PlayerBar(usual, now, width: 361)
        XCTAssertEqual(bar.buttons, [.airplay, .radio])
        XCTAssertTrue(bar.hasQueue)
        XCTAssertEqual(bar.menu, [.lyrics, .session, .save, .share, .album, .artist, .speed, .sound, .quality, .download])
        XCTAssertEqual(bar.slot, 48)
    }

    func testPinsKeepTheirOrderAndLeaveTheMenu() {
        let bar = PlayerBar([.sound, .lyrics, .share], now, width: 361)
        XCTAssertEqual(bar.buttons, [.lyrics, .share, .sound])
        XCTAssertFalse(bar.hasQueue)
        XCTAssertEqual(bar.menu, [.airplay, .radio, .queue, .session, .save, .album, .artist, .speed, .quality, .download])
    }

    func testWhatTheSongAndTheAppDoNotHave() {
        var now = now
        (now.hasRadio, now.streams, now.hasAlbum, now.hasArtist) = (false, false, false, false)
        let bar = PlayerBar([.radio, .album, .lyrics], now, width: 361)
        XCTAssertEqual(bar.buttons, [.lyrics])
        XCTAssertEqual(bar.menu, [.airplay, .queue, .session, .save, .share, .speed, .sound, .download])
        XCTAssertEqual(now.reason(.quality), "Nothing streams in Offline")
        XCTAssertEqual(now.reason(.album), "This song names no album")
        XCTAssertNil(now.reason(.queue))
        // All of it can still be pinned and unpinned, but for a radio that there isn't.
        XCTAssertEqual(PlayerBar.choices([], now), PlayerAction.allCases.filter { $0 != .radio && $0 != .post })
        XCTAssertEqual(PlayerBar.choices(usual, now), PlayerAction.allCases.filter { $0 != .post })
        XCTAssertEqual(now.reason(.post), "Community is turned off")
        now.hasCommunity = true
        XCTAssertEqual(PlayerBar.choices(usual, now), PlayerAction.allCases)
        XCTAssertEqual(PlayerBar([], now, width: 361).menu, [.airplay, .lyrics, .queue, .session, .save, .share, .post, .speed, .sound, .download])
    }

    func testInASessionTheQueueIsTheRooms() {
        var now = now
        (now.isInSession, now.isHere) = (true, true)
        XCTAssertEqual(PlayerBar([], now, width: 361).menu, [.airplay, .lyrics, .save, .share, .album, .artist, .sound, .quality])
        XCTAssertNotNil(now.reason(.speed))
    }

    func testAVersionWithoutSessionsOffersNone() {
        var now = now
        now.hasSessions = false
        XCTAssertFalse(PlayerBar([], now, width: 361).menu.contains(.session))
        XCTAssertFalse(PlayerBar.choices([], now).contains(.session))
        XCTAssertFalse(PlayerBar([.session], now, width: 361).buttons.contains(.session), "nor where another version pinned it")
    }

    func testASongOnThisPhoneIsNotOfferedForDownload() {
        var now = now
        now.isHere = true
        XCTAssertFalse(PlayerBar(usual, now, width: 361).menu.contains(.download))
        let pinned = PlayerBar([.download], now, width: 361)
        XCTAssertEqual(pinned.buttons, [.download], "pinned it says that it is here")
        XCTAssertFalse(pinned.menu.contains(.download))
    }

    func testAFullBarOnEveryPhone() {
        let full: Set<PlayerAction> = [.radio, .lyrics, .queue, .save, .share]
        // An iPhone 16, with the button for Full art too.
        let bar = PlayerBar(full, now, width: 377, others: 1)
        XCTAssertEqual(bar.buttons.count, 4)
        XCTAssertTrue(bar.noRoom.isEmpty)
        XCTAssertEqual(bar.slot, 377.0 / 8, accuracy: 0.001)
        // An iPhone SE, 375 wide: just.
        XCTAssertTrue(PlayerBar(full, now, width: 359, others: 1).noRoom.isEmpty)
        // One with larger letters, 320 wide: the last one waits in the menu, and the queue stays.
        let small = PlayerBar(full, now, width: 304, others: 1)
        XCTAssertEqual(small.buttons, [.radio, .lyrics])
        XCTAssertEqual(small.noRoom, [.save, .share])
        XCTAssertTrue(small.hasQueue)
        XCTAssertEqual(small.menu, [.airplay, .session, .save, .share, .album, .artist, .speed, .sound, .quality, .download])
        XCTAssertGreaterThanOrEqual(small.slot, 44)
        XCTAssertEqual(PlayerBar(full, now, width: 800, others: 1).slot, 48)
        XCTAssertEqual(PlayerBar(full, now, width: 0).buttons, [], "before it was laid out")
    }

    func testPinningStopsAtFive() {
        var pins = usual
        for action in [PlayerAction.lyrics, .save] { pins = action.toggled(in: pins) ?? [] }
        XCTAssertEqual(pins.count, 5)
        XCTAssertNil(PlayerAction.speed.toggled(in: pins))
        XCTAssertEqual(PlayerAction.radio.toggled(in: pins)?.count, 4)
    }

    func testWhatIsKept() {
        XCTAssertEqual(PlayerAction.pins(nil), usual)
        XCTAssertEqual(PlayerAction.pins([]), [], "nothing pinned is a choice too")
        XCTAssertEqual(PlayerAction.pins(["share", "gone", "lyrics"]), [.lyrics, .share])
        XCTAssertEqual(PlayerAction.pins(PlayerAction.allCases.map(\.rawValue)).count, 5)
        XCTAssertEqual(TitleButton(nil), .sleep)
        XCTAssertEqual(TitleButton("gone"), .sleep)
        for button in TitleButton.all { XCTAssertEqual(TitleButton(button.key), button) }
        XCTAssertEqual(TitleButton.all.map(\.name), ["Sleep timer", "Nothing", "Lyrics", "Queue", "Radio", "Playback speed", "Save to Playlist", "Share song", "Download", "View Album"])
    }
}
