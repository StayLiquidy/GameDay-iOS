import XCTest
import UIKit
@testable import GameDay

final class PadLayoutTests: XCTestCase {
    // MARK: Fixtures

    private func event(_ id: String, score: String? = nil) -> SportsEvent {
        SportsEvent(
            id: id, title: "Away at Home", sport: .nfl, league: "NFL",
            start: Date(timeIntervalSince1970: 0), status: "Scheduled",
            state: "pre", teams: [], broadcasts: [], score: score
        )
    }

    private func channel(_ id: Int) -> LiveChannel {
        LiveChannel(streamID: id, name: "Demo \(id)", categoryID: nil)
    }

    private func feed(_ id: Int, _ tier: FeedTier) -> MatchedFeed {
        MatchedFeed(channel: channel(id), confidence: 50, reason: "test", tier: tier)
    }

    private func assertLayout(
        _ layout: PaneLayout,
        list: CGFloat,
        watch: CGFloat,
        sideBySide: Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(layout.listWidth, list, accuracy: 0.0001, "listWidth", file: file, line: line)
        XCTAssertEqual(layout.watchWidth, watch, accuracy: 0.0001, "watchWidth", file: file, line: line)
        XCTAssertEqual(layout.isSideBySide, sideBySide, "isSideBySide", file: file, line: line)
    }

    // MARK: PaneLayout

    func testPaneLayoutSideBySideWidths() {
        assertLayout(
            PaneLayout.make(size: CGSize(width: 1366, height: 1024), hasSelection: true, isFullscreen: false),
            list: 400, watch: 966, sideBySide: true
        )
        assertLayout(
            PaneLayout.make(size: CGSize(width: 1080, height: 810), hasSelection: true, isFullscreen: false),
            list: 367.2, watch: 712.8, sideBySide: true
        )
        assertLayout(
            PaneLayout.make(size: CGSize(width: 960, height: 700), hasSelection: true, isFullscreen: false),
            list: 326.4, watch: 633.6, sideBySide: true
        )
    }

    func testPaneLayoutSideBySideKeepsEmptyWatchPaneWithoutSelection() {
        assertLayout(
            PaneLayout.make(size: CGSize(width: 1366, height: 1024), hasSelection: false, isFullscreen: false),
            list: 400, watch: 966, sideBySide: true
        )
    }

    func testPaneLayoutBelowBreakpointsIsNotSideBySide() {
        let sizes: [(CGFloat, CGFloat)] = [(959, 700), (1024, 1366), (820, 1180), (507, 800)]
        for (width, height) in sizes {
            let layout = PaneLayout.make(
                size: CGSize(width: width, height: height), hasSelection: true, isFullscreen: false
            )
            XCTAssertFalse(layout.isSideBySide, "\(width)x\(height) should not be side by side")
        }
    }

    func testPaneLayoutNotSideBySideShowsOnePane() {
        let sizes: [(CGFloat, CGFloat)] = [(959, 700), (1024, 1366), (820, 1180), (507, 800)]
        for (width, height) in sizes {
            let size = CGSize(width: width, height: height)
            assertLayout(
                PaneLayout.make(size: size, hasSelection: false, isFullscreen: false),
                list: width, watch: 0, sideBySide: false
            )
            assertLayout(
                PaneLayout.make(size: size, hasSelection: true, isFullscreen: false),
                list: 0, watch: width, sideBySide: false
            )
        }
    }

    func testPaneLayoutFullscreenShowsOnlyTheWatchPane() {
        assertLayout(
            PaneLayout.make(size: CGSize(width: 1366, height: 1024), hasSelection: true, isFullscreen: true),
            list: 0, watch: 1366, sideBySide: false
        )
        assertLayout(
            PaneLayout.make(size: CGSize(width: 820, height: 1180), hasSelection: true, isFullscreen: true),
            list: 0, watch: 820, sideBySide: false
        )
    }

    func testPaneLayoutFullscreenWithoutSelectionIsTreatedAsNotFullscreen() {
        assertLayout(
            PaneLayout.make(size: CGSize(width: 1366, height: 1024), hasSelection: false, isFullscreen: true),
            list: 400, watch: 966, sideBySide: true
        )
        assertLayout(
            PaneLayout.make(size: CGSize(width: 820, height: 1180), hasSelection: false, isFullscreen: true),
            list: 820, watch: 0, sideBySide: false
        )
    }

    func testPaneLayoutZeroAndNegativeSizesNeverProduceNegativeWidths() {
        for size in [CGSize.zero, CGSize(width: -10, height: -20)] {
            for hasSelection in [false, true] {
                for isFullscreen in [false, true] {
                    assertLayout(
                        PaneLayout.make(size: size, hasSelection: hasSelection, isFullscreen: isFullscreen),
                        list: 0, watch: 0, sideBySide: false
                    )
                }
            }
        }
    }

    // MARK: VideoSizing

    func testVideoSizingOnIPhoneIsSixteenNineOfWidth() {
        XCTAssertEqual(
            VideoSizing.height(in: CGSize(width: 393, height: 759), isFullscreen: false, isPad: false),
            221.0625, accuracy: 0.0001
        )
    }

    func testVideoSizingOnIPadCapsAtSixtyPercentOfHeight() {
        XCTAssertEqual(
            VideoSizing.height(in: CGSize(width: 900, height: 600), isFullscreen: false, isPad: true),
            360, accuracy: 0.0001
        )
        // 16:9 of 966 is 543.375, which the 60% height cap (540) trims.
        XCTAssertEqual(
            VideoSizing.height(in: CGSize(width: 966, height: 900), isFullscreen: false, isPad: true),
            540, accuracy: 0.0001
        )
    }

    func testVideoSizingOnIPadUsesSixteenNineOfWidthBelowTheCap() {
        XCTAssertEqual(
            VideoSizing.height(in: CGSize(width: 966, height: 1024), isFullscreen: false, isPad: true),
            543.375, accuracy: 0.0001
        )
    }

    func testVideoSizingFullscreenUsesFullHeight() {
        XCTAssertEqual(
            VideoSizing.height(in: CGSize(width: 393, height: 759), isFullscreen: true, isPad: false),
            759, accuracy: 0.0001
        )
        XCTAssertEqual(
            VideoSizing.height(in: CGSize(width: 900, height: 600), isFullscreen: true, isPad: true),
            600, accuracy: 0.0001
        )
    }

    // MARK: WatchSelection

    func testWatchSelectionUsesOnlyIDForEqualityAndHashing() {
        let original = WatchSelection.game(event("7", score: "AWAY 0 — HOME 0"))
        let refreshed = WatchSelection.game(event("7", score: "AWAY 7 — HOME 3"))
        XCTAssertEqual(original, refreshed)
        XCTAssertEqual(original.hashValue, refreshed.hashValue)
        XCTAssertEqual(Set([original, refreshed]).count, 1)
        XCTAssertEqual(original.id, "game-7")
    }

    func testWatchSelectionDistinguishesGameAndChannelWithSameID() {
        let game = WatchSelection.game(event("7"))
        let channel = WatchSelection.channel(channel(7))
        XCTAssertEqual(channel.id, "channel-7")
        XCTAssertNotEqual(game, channel)
        XCTAssertEqual(Set([game, channel]).count, 2)
    }

    // MARK: DeviceKind

    @MainActor
    func testDeviceKindMatchesCurrentIdiom() {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCTAssertEqual(DeviceKind.isPad, isPad)
        XCTAssertEqual(DeviceKind.name, isPad ? "iPad" : "iPhone")
    }

    // MARK: GameHandoff

    func testGameHandoffStartsConfirmedFeedOnceAfterSwitchWhilePlaying() {
        var handoff = GameHandoff()
        let confirmed = feed(1, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true)
        XCTAssertEqual(handoff.feedToStart(eventID: "g1", selected: confirmed), confirmed)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: confirmed))
    }

    func testGameHandoffStartsNothingWhenNotPlayingOrBeforeSwitch() {
        var notPlaying = GameHandoff()
        notPlaying.switched(to: "g1", wasPlaying: false)
        XCTAssertNil(notPlaying.feedToStart(eventID: "g1", selected: feed(1, .confirmed)))

        var fresh = GameHandoff()
        XCTAssertNil(fresh.feedToStart(eventID: "g1", selected: feed(1, .confirmed)))
    }

    func testGameHandoffIgnoresUnconfirmedOrMissingFeedUntilConfirmed() {
        let confirmed = feed(1, .confirmed)
        let candidates: [MatchedFeed?] = [feed(2, .likely), feed(3, .possible), nil]
        for candidate in candidates {
            var handoff = GameHandoff()
            handoff.switched(to: "g1", wasPlaying: true)
            XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: candidate))
            XCTAssertEqual(handoff.feedToStart(eventID: "g1", selected: confirmed), confirmed)
        }
    }

    func testGameHandoffIgnoresDifferentEventIDWithoutConsumingWait() {
        var handoff = GameHandoff()
        let confirmed = feed(1, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true)
        XCTAssertNil(handoff.feedToStart(eventID: "g2", selected: confirmed))
        XCTAssertEqual(handoff.feedToStart(eventID: "g1", selected: confirmed), confirmed)
    }

    func testGameHandoffCancelStopsWaiting() {
        var handoff = GameHandoff()
        let confirmed = feed(1, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true)
        handoff.cancel()
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: confirmed))

        var unconfirmed = GameHandoff()
        unconfirmed.switched(to: "g1", wasPlaying: true)
        XCTAssertNil(unconfirmed.feedToStart(eventID: "g1", selected: feed(2, .likely)))
        unconfirmed.cancel()
        XCTAssertNil(unconfirmed.feedToStart(eventID: "g1", selected: confirmed))
    }

    func testGameHandoffNextSwitchReplacesWaitingEvent() {
        var handoff = GameHandoff()
        let first = feed(1, .confirmed)
        let second = feed(2, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: feed(3, .likely)))
        handoff.switched(to: "g2", wasPlaying: true)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: first))
        XCTAssertEqual(handoff.feedToStart(eventID: "g2", selected: second), second)
    }

    func testGameHandoffSwitchWithoutPlaybackClearsWaitingEvent() {
        var handoff = GameHandoff()
        handoff.switched(to: "g1", wasPlaying: true)
        handoff.switched(to: "g2", wasPlaying: false)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: feed(1, .confirmed)))
        XCTAssertNil(handoff.feedToStart(eventID: "g2", selected: feed(2, .confirmed)))
    }
}
