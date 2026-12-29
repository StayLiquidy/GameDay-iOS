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

    func testWatchPaneBarHidesOnlySideBySideWithNothingPushed() {
        let wide = PaneLayout.make(size: CGSize(width: 1080, height: 810), hasSelection: true, isFullscreen: false)
        XCTAssertTrue(wide.hidesWatchBar(hasPushedScreen: false))
        XCTAssertFalse(wide.hidesWatchBar(hasPushedScreen: true))
        // One pane at a time needs the bar for "Back to games".
        let narrow = PaneLayout.make(size: CGSize(width: 810, height: 1080), hasSelection: true, isFullscreen: false)
        XCTAssertFalse(narrow.hidesWatchBar(hasPushedScreen: false))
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

    private let t0 = ContinuousClock.now
    /// Well after the wait that follows a switch.
    private var settled: ContinuousClock.Instant { t0 + .seconds(5) }

    func testGameHandoffStartsConfirmedFeedOnceAfterSwitchWhilePlaying() {
        var handoff = GameHandoff()
        let confirmed = feed(1, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true, at: t0)
        XCTAssertEqual(handoff.feedToStart(eventID: "g1", selected: confirmed, at: settled), confirmed)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: confirmed, at: settled))
    }

    func testGameHandoffStartsNothingWhenNotPlayingOrBeforeSwitch() {
        var notPlaying = GameHandoff()
        notPlaying.switched(to: "g1", wasPlaying: false, at: t0)
        XCTAssertNil(notPlaying.feedToStart(eventID: "g1", selected: feed(1, .confirmed), at: settled))

        var fresh = GameHandoff()
        XCTAssertNil(fresh.feedToStart(eventID: "g1", selected: feed(1, .confirmed), at: settled))
    }

    func testGameHandoffEndsWithFirstResultThatHasNoConfirmedFeed() {
        let candidates: [MatchedFeed?] = [feed(2, .likely), feed(3, .possible), nil]
        for candidate in candidates {
            var handoff = GameHandoff()
            handoff.switched(to: "g1", wasPlaying: true, at: t0)
            XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: candidate, at: settled))
            // A confirmed feed that appears minutes later must not start by itself.
            XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: feed(1, .confirmed), at: settled))
        }
    }

    func testGameHandoffIgnoresDifferentEventIDWithoutConsumingWait() {
        var handoff = GameHandoff()
        let confirmed = feed(1, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true, at: t0)
        XCTAssertNil(handoff.feedToStart(eventID: "g2", selected: confirmed, at: settled))
        XCTAssertEqual(handoff.feedToStart(eventID: "g1", selected: confirmed, at: settled), confirmed)
    }

    func testGameHandoffCancelStopsWaiting() {
        var handoff = GameHandoff()
        handoff.switched(to: "g1", wasPlaying: true, at: t0)
        handoff.cancel()
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: feed(1, .confirmed), at: settled))
    }

    func testGameHandoffQuickSwitchesKeepWaitingForTheLastGame() {
        var handoff = GameHandoff()
        let third = feed(3, .confirmed)
        handoff.switched(to: "a", wasPlaying: true, at: t0)
        // Nothing is playing while the first handoff waits.
        handoff.switched(to: "b", wasPlaying: false, at: t0)
        handoff.switched(to: "c", wasPlaying: false, at: t0)
        XCTAssertNil(handoff.feedToStart(eventID: "a", selected: feed(1, .confirmed), at: settled))
        XCTAssertNil(handoff.feedToStart(eventID: "b", selected: feed(2, .confirmed), at: settled))
        XCTAssertEqual(handoff.feedToStart(eventID: "c", selected: third, at: settled), third)
    }

    func testGameHandoffSwitchAfterCancelOrFinishedResultWaitsForPlay() {
        var cancelled = GameHandoff()
        cancelled.switched(to: "g1", wasPlaying: true, at: t0)
        cancelled.cancel()
        cancelled.switched(to: "g2", wasPlaying: false, at: t0)
        XCTAssertNil(cancelled.feedToStart(eventID: "g2", selected: feed(2, .confirmed), at: settled))

        var finished = GameHandoff()
        finished.switched(to: "g1", wasPlaying: true, at: t0)
        XCTAssertNil(finished.feedToStart(eventID: "g1", selected: nil, at: settled))
        finished.switched(to: "g2", wasPlaying: false, at: t0)
        XCTAssertNil(finished.feedToStart(eventID: "g2", selected: feed(2, .confirmed), at: settled))
    }

    // The wait keeps a new connection from opening before the old one closed.

    func testGameHandoffHoldsAConfirmedFeedUntilSixHundredMillisecondsAfterTheSwitch() {
        var handoff = GameHandoff()
        let confirmed = feed(1, .confirmed)
        handoff.switched(to: "g1", wasPlaying: true, at: t0)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: confirmed, at: t0 + .milliseconds(599)))
        XCTAssertEqual(handoff.startTime(eventID: "g1"), t0 + .milliseconds(600))
        XCTAssertEqual(handoff.feedToStart(eventID: "g1", selected: confirmed, at: t0 + .milliseconds(600)), confirmed)
        XCTAssertNil(handoff.startTime(eventID: "g1"))
    }

    func testGameHandoffAnotherSwitchRestartsTheWait() {
        var handoff = GameHandoff()
        let second = feed(2, .confirmed)
        handoff.switched(to: "a", wasPlaying: true, at: t0)
        handoff.switched(to: "b", wasPlaying: false, at: t0 + .milliseconds(400))
        XCTAssertNil(handoff.startTime(eventID: "a"))
        XCTAssertNil(handoff.feedToStart(eventID: "b", selected: second, at: t0 + .milliseconds(999)))
        XCTAssertEqual(handoff.feedToStart(eventID: "b", selected: second, at: t0 + .milliseconds(1000)), second)
    }

    func testGameHandoffCancelDuringTheWaitStartsNothing() {
        var handoff = GameHandoff()
        handoff.switched(to: "g1", wasPlaying: true, at: t0)
        handoff.cancel()
        XCTAssertNil(handoff.startTime(eventID: "g1"))
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: feed(1, .confirmed), at: settled))
    }

    func testGameHandoffHasNoWaitAfterAResultWithoutAConfirmedFeed() {
        var handoff = GameHandoff()
        handoff.switched(to: "g1", wasPlaying: true, at: t0)
        XCTAssertNil(handoff.feedToStart(eventID: "g1", selected: nil, at: t0))
        XCTAssertNil(handoff.startTime(eventID: "g1"))
    }

    // MARK: PadWatchState

    @MainActor
    func testPadWatchStateChoosingAnotherGameResetsPaneNavigation() {
        let pad = PadWatchState()
        pad.choose(.game(event("1")))
        pad.path.append(ChannelSearchRoute(query: "Falcons"))
        pad.choose(.game(event("2")))
        XCTAssertTrue(pad.path.isEmpty)
        XCTAssertEqual(pad.selection?.id, "game-2")
    }

    @MainActor
    func testPadWatchStateChoosingTheOpenGameWithNothingPushedDoesNothing() {
        let pad = PadWatchState()
        pad.choose(.game(event("1", score: "AWAY 0 — HOME 0")))
        let first = pad.stackID
        pad.choose(.game(event("1", score: "AWAY 7 — HOME 0")))
        XCTAssertEqual(pad.stackID, first)
        XCTAssertEqual(pad.selection?.id, "game-1")
    }

    @MainActor
    func testPadWatchStateChoosingTheOpenGameReturnsToItsScreen() {
        let pad = PadWatchState()
        pad.choose(.game(event("1")))
        let first = pad.stackID
        // One pushed screen pops, and the game screen under it stays as it was.
        pad.path.append(ChannelSearchRoute(query: "Falcons"))
        pad.choose(.game(event("1")))
        XCTAssertTrue(pad.path.isEmpty)
        XCTAssertEqual(pad.stackID, first)

        // Two need a fresh stack.
        pad.path.append(ChannelSearchRoute(query: "Falcons"))
        pad.path.append(channel(1))
        pad.choose(.game(event("1")))
        XCTAssertTrue(pad.path.isEmpty)
        XCTAssertNotEqual(pad.stackID, first)
    }

    @MainActor
    func testPadWatchStateKnowsWhichGameIsChosen() {
        let pad = PadWatchState()
        XCTAssertFalse(pad.isChosen(eventID: "1"))
        pad.choose(.game(event("1")))
        XCTAssertTrue(pad.isChosen(eventID: "1"))
        pad.choose(.channel(channel(1)))
        XCTAssertFalse(pad.isChosen(eventID: "1"))
    }

    @MainActor
    func testPadWatchStateCloseClearsSelectionNavigationAndFullScreen() {
        let pad = PadWatchState()
        pad.choose(.game(event("1")))
        pad.path.append(ChannelSearchRoute(query: "Falcons"))
        pad.isFullscreen = true
        pad.close()
        XCTAssertNil(pad.selection)
        XCTAssertTrue(pad.path.isEmpty)
        XCTAssertFalse(pad.isFullscreen)
    }

    @MainActor
    func testPadWatchStateStartsAFreshStackOnlyWhenScreensWerePushed() {
        let pad = PadWatchState()
        pad.choose(.game(event("1")))
        let first = pad.stackID
        // Nothing pushed: the stack, and the game screen in it, stay.
        pad.choose(.game(event("2")))
        XCTAssertEqual(pad.stackID, first)

        pad.path.append(ChannelSearchRoute(query: "Falcons"))
        pad.path.append(channel(1))
        pad.choose(.game(event("3")))
        XCTAssertNotEqual(pad.stackID, first)
    }
}
