import XCTest
@testable import GameDay

final class GamePresentationTests: XCTestCase {
    // MARK: Fixtures

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    /// Sunday, December 27 2026, 12:00 PM Eastern.
    private let noon = Date(timeIntervalSince1970: 1_798_390_800)

    private let lions = SportsTeam(name: "Detroit Lions", shortName: "Lions", abbreviation: "DET")
    private let bears = SportsTeam(name: "Chicago Bears", shortName: "Bears", abbreviation: "CHI")

    private func game(
        _ id: String = "g",
        title: String = "Chicago Bears at Detroit Lions",
        sport: Sport = .nfl,
        start: Date? = nil,
        status: String = "Scheduled",
        state: String = "pre",
        teams: [SportsTeam]? = nil,
        broadcasts: [String] = ["FOX"],
        score: String? = nil
    ) -> SportsEvent {
        SportsEvent(
            id: id, title: title, sport: sport, league: sport.rawValue,
            start: start ?? noon.addingTimeInterval(3600), status: status, state: state,
            teams: teams ?? [lions, bears], broadcasts: broadcasts, score: score
        )
    }

    private func feed(_ id: Int, _ tier: FeedTier) -> MatchedFeed {
        MatchedFeed(channel: LiveChannel(streamID: id, name: "Demo \(id)", categoryID: "1"), confidence: 50, reason: "r", tier: tier)
    }

    // MARK: Matchup

    func testAwayTeamIsListedFirst() {
        // ESPN lists the home team first; the title reads "Away at Home".
        XCTAssertEqual(GamePresentation.matchup(game()).map(\.shortName), ["Bears", "Lions"])
    }

    func testTeamsAbsentFromTitleStillListAwayFirst() {
        let event = game(title: "Unnamed event")
        XCTAssertEqual(GamePresentation.matchup(event).map(\.shortName), ["Bears", "Lions"])
    }

    func testTeamScoreIsReadByAbbreviation() {
        let score = "DET 17 — CHI 14"
        XCTAssertEqual(GamePresentation.teamScore(for: bears, in: score), "14")
        XCTAssertEqual(GamePresentation.teamScore(for: lions, in: score), "17")
        XCTAssertNil(GamePresentation.teamScore(for: lions, in: "GB 3 — MIN 0"))
    }

    // MARK: Feed status

    func testFeedStatus() {
        XCTAssertNil(FeedStatus(feeds: nil), "not checked yet")
        XCTAssertEqual(FeedStatus(feeds: []), .noFeed)
        XCTAssertEqual(FeedStatus(feeds: [feed(1, .possible)]), .noFeed)
        XCTAssertEqual(FeedStatus(feeds: [feed(1, .possible), feed(2, .likely)]), .likely)
        XCTAssertEqual(FeedStatus(feeds: [feed(1, .likely), feed(2, .confirmed)]), .ready)
        XCTAssertEqual(FeedStatus.ready.label, "Feed ready")
        XCTAssertEqual(FeedStatus.likely.label, "Likely feed")
        XCTAssertEqual(FeedStatus.noFeed.label, "No feed yet")
    }

    // MARK: Time

    func testTimeText() {
        XCTAssertEqual(GamePresentation.timeText(game(), now: noon, calendar: calendar), "1:00 PM")
        let nextDay = game(start: noon.addingTimeInterval(25 * 3600))
        XCTAssertEqual(GamePresentation.timeText(nextDay, now: noon, calendar: calendar), "Mon 1:00 PM")
        let live = game(status: "8:42 - 3rd", state: "in")
        XCTAssertEqual(GamePresentation.timeText(live, now: noon, calendar: calendar), "8:42 - 3rd")
        let final = game(status: "Final", state: "post")
        XCTAssertEqual(GamePresentation.timeText(final, now: noon, calendar: calendar), "Final")
    }

    // MARK: Accessibility

    func testRowReadsAsASentence() {
        let sentence = GamePresentation.accessibilityLabel(
            game(), status: .ready, showScore: false, favorites: [], now: noon, calendar: calendar
        )
        XCTAssertEqual(sentence, "Chicago Bears at Detroit Lions, 1:00 PM, on FOX, feed ready.")
    }

    func testLiveRowSentenceWithScoreAndFavorite() {
        let event = game(status: "8:42 - 3rd", state: "in", score: "DET 17 — CHI 14")
        let sentence = GamePresentation.accessibilityLabel(
            event, status: nil, showScore: true,
            favorites: [FavoriteTeam(sport: .nfl, name: "Detroit Lions")], now: noon, calendar: calendar
        )
        XCTAssertEqual(sentence, "Chicago Bears 14 at Detroit Lions 17, favorite, live, 8:42 - 3rd, on FOX.")
    }

    func testHiddenScoreIsNotSpoken() {
        let event = game(status: "8:42 - 3rd", state: "in", score: "DET 17 — CHI 14")
        let sentence = GamePresentation.accessibilityLabel(
            event, status: nil, showScore: false, favorites: [], now: noon, calendar: calendar
        )
        XCTAssertFalse(sentence.contains("17"))
    }

    func testEventWithoutTeamsSpeaksItsTitle() {
        let card = game(title: "UFC 400: Demo vs Sample", sport: .ufc, teams: [], broadcasts: [])
        let sentence = GamePresentation.accessibilityLabel(
            card, status: .noFeed, showScore: true, favorites: [], now: noon, calendar: calendar
        )
        XCTAssertEqual(sentence, "UFC 400: Demo vs Sample, 1:00 PM, no feed yet.")
    }

    // MARK: Filtering

    private func sections() -> [GameSection] {
        [
            GameSection(id: "live", title: "Live Now", events: [game("a", sport: .nba, state: "in")]),
            GameSection(id: "kickoff-x", title: "Sun 1:00 PM · 2 games", events: [
                game("b"),
                game("c", title: "Demo Hawks at Demo Owls", sport: .nhl, teams: [])
            ])
        ]
    }

    func testAllSportsAndEmptySearchKeepEverything() {
        let result = GameListFilter.apply(sections(), sport: .all, query: "", searchKeys: GameListFilter.searchKeys(sections()))
        XCTAssertEqual(result.map(\.title), ["Live Now", "Sun 1:00 PM · 2 games"])
    }

    func testSportFilterDropsEmptySectionsAndRecounts() {
        let result = GameListFilter.apply(sections(), sport: .nfl, query: "", searchKeys: GameListFilter.searchKeys(sections()))
        XCTAssertEqual(result.map(\.id), ["kickoff-x"])
        XCTAssertEqual(result.first?.title, "Sun 1:00 PM · 1 game")
        XCTAssertEqual(result.first?.events.map(\.id), ["b"])
    }

    func testSearchMatchesTeamNames() {
        let result = GameListFilter.apply(sections(), sport: .all, query: "owls", searchKeys: GameListFilter.searchKeys(sections()))
        XCTAssertEqual(result.flatMap(\.events).map(\.id), ["c"])
    }

    func testOnlySportsWithGamesAreOffered() {
        XCTAssertEqual(GameListFilter.sports(in: sections()), [.all, .nfl, .nhl, .nba])
    }

    func testFinishedCollapsesOnlyAboveFive() {
        let events = (0..<6).map { game("\($0)", state: "post") }
        XCTAssertTrue(GameListFilter.collapsesByDefault(GameSection(id: "finished", title: "Finished", events: events)))
        XCTAssertFalse(GameListFilter.collapsesByDefault(GameSection(id: "finished", title: "Finished", events: Array(events.prefix(5)))))
        XCTAssertFalse(GameListFilter.collapsesByDefault(GameSection(id: "live", title: "Live Now", events: events)))
    }

    // MARK: Feed selection

    func testBestFeedIsSelectedAndGrouped() {
        var selection = FeedSelection()
        selection.update([feed(1, .confirmed), feed(2, .confirmed), feed(3, .likely), feed(4, .possible)])
        XCTAssertEqual(selection.selected?.id, 1)
        XCTAssertEqual(selection.backups.map(\.id), [2])
        XCTAssertEqual(selection.likely.map(\.id), [3])
        XCTAssertEqual(selection.possible.map(\.id), [4])
    }

    func testOtherPossibilitiesAreNeverPreselected() {
        var selection = FeedSelection()
        selection.update([feed(4, .possible)])
        XCTAssertNil(selection.selected)
    }

    func testSelectionImprovesUntilTheUserCommits() {
        var selection = FeedSelection()
        selection.update([feed(3, .likely)])
        selection.update([feed(1, .confirmed), feed(3, .likely)])
        XCTAssertEqual(selection.selected?.id, 1)
    }

    func testPickedFeedSurvivesNewMatches() {
        var selection = FeedSelection()
        selection.update([feed(1, .confirmed), feed(2, .confirmed)])
        selection.pick(feed(2, .confirmed))
        selection.update([feed(9, .confirmed), feed(1, .confirmed)])
        XCTAssertEqual(selection.selected?.id, 2)
        XCTAssertEqual(selection.backups.map(\.id), [9, 1])
    }

    func testPlayingFeedSurvivesNewMatches() {
        var selection = FeedSelection()
        selection.update([feed(3, .likely)])
        selection.commit()
        selection.update([feed(1, .confirmed), feed(3, .likely)])
        XCTAssertEqual(selection.selected?.id, 3)
    }

    func testNextSkipsOtherPossibilitiesAndWraps() {
        var selection = FeedSelection()
        selection.update([feed(1, .confirmed), feed(2, .likely), feed(4, .possible)])
        XCTAssertEqual(selection.next()?.id, 2)
        selection.pick(feed(2, .likely))
        XCTAssertEqual(selection.next()?.id, 1)
    }

    func testNextContinuesThroughPossibilitiesOnceUserPickedOne() {
        var selection = FeedSelection()
        selection.update([feed(1, .confirmed), feed(4, .possible), feed(5, .possible)])
        selection.pick(feed(4, .possible))
        XCTAssertEqual(selection.next()?.id, 5)
    }

    func testNoNextWhenThereIsOnlyTheSelectedFeed() {
        var selection = FeedSelection()
        selection.update([feed(1, .confirmed), feed(4, .possible)])
        XCTAssertNil(selection.next())
    }
}
