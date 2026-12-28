import XCTest
@testable import GameDay

final class GameBrowserTests: XCTestCase {
    private func makeDefaults() -> (defaults: UserDefaults, name: String) {
        let name = "GameBrowserTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    func testNewSportCasesMatchPlanRawValues() {
        XCTAssertEqual(Sport.ncaab.rawValue, "NCAAB")
        XCTAssertEqual(Sport.ufc.rawValue, "UFC")
        XCTAssertTrue(Sport.allCases.contains(.ncaab))
        XCTAssertTrue(Sport.allCases.contains(.ufc))
    }

    func testCollegeBasketballAndUFCClassification() {
        for phrase in ["NCAAB", "NCAAM", "College Basketball", "NCAA Men's Basketball"] {
            XCTAssertTrue(SportsClassifier.sports(in: phrase).contains(.ncaab), phrase)
        }
        XCTAssertEqual(SportsClassifier.sports(in: "UFC"), [.ufc])
        XCTAssertEqual(SportsClassifier.sports(in: "MMA"), [.ufc])
        XCTAssertFalse(SportsClassifier.sports(in: "UFC").contains(.other))
        XCTAssertFalse(SportsClassifier.sports(in: "MMA").contains(.other))
        XCTAssertTrue(SportsClassifier.sports(in: "Boxing").contains(.other))

        // Bare basketball stays an NBA phrase in classification, just like bare
        // football stays a soccer phrase; the matcher treats both as ambiguous.
        XCTAssertEqual(SportsClassifier.sports(in: "Basketball"), [.nba])
        XCTAssertEqual(SportsClassifier.sports(in: "Football"), [.soccer])
    }

    @MainActor
    func testNewSportsAddedToSavedSmartConfigOnce() throws {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertTrue(SmartSelectionConfig.default.sports.contains(.ncaab))
        XCTAssertTrue(SmartSelectionConfig.default.sports.contains(.ufc))

        // This matches what an older build wrote: no new sports and no marker.
        let oldConfig = SmartSelectionConfig(countries: ["US"], sports: [.nfl, .nba, .other], keepUnlabeled: true)
        defaults.set(try JSONEncoder().encode(oldConfig), forKey: "smartConfig")

        let model = AppModel(defaults: defaults)
        XCTAssertTrue(model.smartConfig.sports.contains(.ncaab))
        XCTAssertTrue(model.smartConfig.sports.contains(.ufc))
        XCTAssertTrue(model.smartConfig.sports.contains(.nfl))
        XCTAssertTrue(model.smartConfig.sports.contains(.nba))
        XCTAssertTrue(model.smartConfig.sports.contains(.other))

        // A UFC channel the old config kept under .other is still kept after migration.
        let category = LiveCategory(id: "sports", name: "US: Sports")
        let channel = LiveChannel(streamID: 1, name: "UFC 336: Van vs. Kape", categoryID: "sports")
        let excluded = SmartSelectionRefresh.recompute(
            channels: [channel],
            categories: [category],
            config: model.smartConfig,
            overriddenCategoryIDs: []
        )
        XCTAssertFalse(excluded.contains(1))

        // The migration is written back so a later removal is not undone.
        let savedData = try XCTUnwrap(defaults.data(forKey: "smartConfig"))
        let saved = try JSONDecoder().decode(SmartSelectionConfig.self, from: savedData)
        XCTAssertTrue(saved.sports.contains(.ncaab))
        XCTAssertTrue(saved.sports.contains(.ufc))

        var reduced = model.smartConfig
        reduced.sports.remove(.ncaab)
        reduced.sports.remove(.ufc)
        model.applySmartSelection(SmartSelectionResult(config: reduced, excludedIDs: [], rows: [], keptCount: 0))

        let reloaded = AppModel(defaults: defaults)
        XCTAssertFalse(reloaded.smartConfig.sports.contains(.ncaab))
        XCTAssertFalse(reloaded.smartConfig.sports.contains(.ufc))
        XCTAssertTrue(reloaded.smartConfig.sports.contains(.nfl))
    }

    // MARK: - Schedule service

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func ufcCard(
        id: String,
        name: String,
        bouts: [(date: String, state: String, detail: String)]
    ) -> [String: Any] {
        [
            "id": id,
            "name": name,
            "date": "2026-12-27T23:00Z",
            "competitions": bouts.enumerated().map { index, bout in
                [
                    "id": "\(id)-bout-\(index)",
                    "date": bout.date,
                    "status": [
                        "type": [
                            "state": bout.state,
                            "shortDetail": bout.detail,
                            "description": bout.detail
                        ]
                    ],
                    "competitors": [
                        ["athlete": ["displayName": "Fighter \(index)A", "shortName": "F\(index)A"]],
                        ["athlete": ["displayName": "Fighter \(index)B", "shortName": "F\(index)B"]]
                    ],
                    "broadcasts": [["names": ["Paramount+"]]]
                ] as [String: Any]
            }
        ]
    }

    private func parseUFC(_ cards: [[String: Any]]) throws -> [SportsEvent] {
        let data = try JSONSerialization.data(withJSONObject: ["events": cards])
        let league = SportsScheduleClient.League(name: "UFC", sport: .ufc, path: "mma/ufc")
        return SportsScheduleClient.parseEvents(data: data, league: league)
    }

    func testUFCCardParsesWithoutTeams() throws {
        let card = ufcCard(id: "600001", name: "UFC 336: Van vs. Kape", bouts: [
            ("2026-12-28T02:00Z", "post", "Final"),
            ("2026-12-27T23:00Z", "post", "Final"),
            ("2026-12-28T00:30Z", "post", "Final")
        ])
        let fightNight = ufcCard(id: "600002", name: "UFC Fight Night: Rodriguez vs. Garcia", bouts: [
            ("2027-01-02T02:00Z", "pre", "Scheduled"),
            ("2027-01-01T23:00Z", "pre", "Scheduled")
        ])
        let liveCard = ufcCard(id: "600003", name: "UFC 337: Alpha vs. Beta", bouts: [
            ("2027-01-09T23:00Z", "pre", "Scheduled"),
            ("2027-01-09T23:30Z", "in", "Round 2 - 3:45")
        ])
        // Some bouts finished and some not is still live, even with none in progress.
        let betweenBouts = ufcCard(id: "600004", name: "UFC 338: Gamma vs. Delta", bouts: [
            ("2027-01-16T23:00Z", "post", "Final"),
            ("2027-01-17T01:00Z", "pre", "Scheduled"),
            ("2027-01-17T02:00Z", "pre", "Scheduled")
        ])
        let allFinished = ufcCard(id: "600005", name: "UFC 339: Epsilon vs. Zeta", bouts: [
            ("2027-01-23T23:00Z", "post", "Final"),
            ("2027-01-24T01:00Z", "post", "Final")
        ])
        let events = try parseUFC([card, fightNight, liveCard, betweenBouts, allFinished])
        XCTAssertEqual(events.count, 5)

        let main = try XCTUnwrap(events.first { $0.id.contains("600001") || $0.title == "UFC 336: Van vs. Kape" })
        XCTAssertEqual(main.title, "UFC 336: Van vs. Kape")
        XCTAssertEqual(main.sport, .ufc)
        XCTAssertEqual(main.league, "UFC")
        XCTAssertTrue(main.teams.isEmpty)
        XCTAssertEqual(main.broadcasts, ["Paramount+"])
        XCTAssertNil(main.score)
        XCTAssertEqual(main.start, utcDate(2026, 12, 27, 23, 0))
        XCTAssertEqual(main.state, "post")
        XCTAssertEqual(main.status, "Final")

        let night = try XCTUnwrap(events.first { $0.title == "UFC Fight Night: Rodriguez vs. Garcia" })
        XCTAssertTrue(night.teams.isEmpty)
        XCTAssertEqual(night.start, utcDate(2027, 1, 1, 23, 0))
        XCTAssertEqual(night.state, "pre")

        let live = try XCTUnwrap(events.first { $0.title == "UFC 337: Alpha vs. Beta" })
        XCTAssertEqual(live.state, "in")
        XCTAssertEqual(live.status, "Round 2 - 3:45")

        let between = try XCTUnwrap(events.first { $0.title == "UFC 338: Gamma vs. Delta" })
        XCTAssertEqual(between.state, "in")
        XCTAssertEqual(between.start, utcDate(2027, 1, 16, 23, 0))

        XCTAssertEqual(events.first { $0.title == "UFC 339: Epsilon vs. Zeta" }?.state, "post")
    }

    private final class RequestRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var dates: [String] = []
        func record(_ date: String) {
            lock.lock()
            dates.append(date)
            lock.unlock()
        }
        var all: [String] {
            lock.lock()
            defer { lock.unlock() }
            return dates
        }
    }

    func testUFCFindsCardInNextSevenDaysWithOneSequentialRequestPerDay() async throws {
        let now = utcDate(2026, 12, 28, 12, 0)
        let league = SportsScheduleClient.League(name: "UFC", sport: .ufc, path: "mma/ufc")
        let expectedDates = SportsScheduleClient.dateStrings(historyDays: league.historyDays, now: now)
        XCTAssertEqual(expectedDates.count, 9)
        XCTAssertEqual(expectedDates.first, "20261227")
        XCTAssertEqual(expectedDates.last, "20270104")
        let targetDate = try XCTUnwrap(expectedDates.dropFirst(5).first)

        let card = SportsEvent(
            id: "espn:mma/ufc:600001",
            title: "UFC 336: Van vs. Kape",
            sport: .ufc,
            league: "UFC",
            start: utcDate(2027, 1, 2, 2, 0),
            status: "Scheduled",
            state: "pre",
            teams: [],
            broadcasts: ["Paramount+"],
            score: nil
        )
        let recorder = RequestRecorder()
        let events = await SportsScheduleClient.fetchEvents(leagues: [league], now: now) { date, _ in
            recorder.record(date)
            return date == targetDate ? [card] : []
        }
        XCTAssertEqual(events.map(\.id), [card.id])
        XCTAssertEqual(recorder.all, expectedDates)
    }

    func testNCAABLeagueUsesSingleDayRequestsWithGroups50() throws {
        let ncaab = try XCTUnwrap(SportsScheduleClient.leagues.first { $0.sport == .ncaab })
        XCTAssertEqual(ncaab.path, "basketball/mens-college-basketball")
        XCTAssertEqual(ncaab.groups, "50")
        XCTAssertEqual(ncaab.historyDays, 1)
        XCTAssertTrue(SportsScheduleClient.leagues.contains { $0.sport == .ufc && $0.path == "mma/ufc" })

        let url = SportsScheduleClient.dayURL(date: "20261228", league: ncaab)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["dates"], "20261228")
        XCTAssertEqual(items["groups"], "50")
        XCTAssertEqual(items["limit"], "1000")
        XCTAssertFalse(items["dates"]?.contains(",") ?? true)
        XCTAssertFalse(items["dates"]?.contains("-") ?? true)

        let now = utcDate(2026, 12, 28, 12, 0)
        let dates = SportsScheduleClient.dateStrings(historyDays: ncaab.historyDays, now: now)
        XCTAssertEqual(dates.count, 9)
        XCTAssertEqual(dates.first, "20261227")
        XCTAssertEqual(dates.last, "20270104")
    }

    // MARK: - Sections

    private func newYorkCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func team(_ name: String, _ shortName: String, _ abbreviation: String) -> SportsTeam {
        SportsTeam(name: name, shortName: shortName, abbreviation: abbreviation)
    }

    private func makeGame(
        id: String,
        title: String,
        sport: Sport = .nfl,
        league: String = "NFL",
        start: Date,
        state: String = "pre",
        status: String = "Scheduled",
        teams: [SportsTeam] = [],
        broadcasts: [String] = [],
        score: String? = nil
    ) -> SportsEvent {
        SportsEvent(
            id: id,
            title: title,
            sport: sport,
            league: league,
            start: start,
            status: state == "post" ? "Final" : status,
            state: state,
            teams: teams,
            broadcasts: broadcasts,
            score: score
        )
    }

    private func testFeed(id: Int, tier: FeedTier) -> MatchedFeed {
        MatchedFeed(
            channel: LiveChannel(streamID: id, name: "Feed \(id)", categoryID: "1"),
            confidence: tier == .confirmed ? 90 : 35,
            reason: "test",
            tier: tier
        )
    }

    func testSectionOrder() {
        let now = utcDate(2026, 12, 27, 14, 0) // Sun 9:00 AM in New York
        let chiefs = team("Kansas City Chiefs", "Chiefs", "KC")
        let bills = team("Buffalo Bills", "Bills", "BUF")
        let favoriteGame = makeGame(
            id: "favorite",
            title: "Buffalo Bills at Kansas City Chiefs",
            start: utcDate(2026, 12, 29, 1, 15),
            teams: [bills, chiefs]
        )
        let liveGame = makeGame(
            id: "live",
            title: "Live Game",
            sport: .nba,
            league: "NBA",
            start: utcDate(2026, 12, 27, 13, 0),
            state: "in",
            status: "Q2 05:10"
        )
        let soonGame = makeGame(
            id: "soon",
            title: "Starting Soon Game",
            start: utcDate(2026, 12, 27, 16, 0)
        )
        let onePM = (0..<6).map { index in
            makeGame(
                id: "one-\(index)",
                title: "One PM Game \(index)",
                start: utcDate(2026, 12, 27, 18, 0),
                teams: [team("Away \(index)", "Away\(index)", "A\(index)"), team("Home \(index)", "Home\(index)", "H\(index)")]
            )
        }
        let lateGame = makeGame(
            id: "late",
            title: "Late Game",
            start: utcDate(2026, 12, 27, 21, 25)
        )
        let finishedGame = makeGame(
            id: "finished",
            title: "Finished Game",
            start: utcDate(2026, 12, 27, 2, 0),
            state: "post"
        )

        let events = [finishedGame, onePM[3], liveGame, soonGame, lateGame, favoriteGame] + onePM.enumerated().compactMap { $0.offset == 3 ? nil : $0.element }
        let sections = GameSections.build(
            events: events,
            favorites: [FavoriteTeam(sport: .nfl, name: "Kansas City Chiefs")],
            matches: [:],
            now: now,
            calendar: newYorkCalendar()
        )

        XCTAssertEqual(sections.map(\.title), [
            "Favorites",
            "Live Now",
            "Starting Soon",
            "Today 1:00 PM · 6 games",
            "Today 4:25 PM · 1 game",
            "Finished"
        ])
        XCTAssertEqual(sections.map(\.id).count, Set(sections.map(\.id)).count)
        XCTAssertEqual(sections[0].events.map(\.id), ["favorite"])
        XCTAssertEqual(sections[1].events.map(\.id), ["live"])
        XCTAssertEqual(sections[2].events.map(\.id), ["soon"])
        XCTAssertEqual(sections[3].events.count, 6)
        XCTAssertEqual(sections[4].events.map(\.id), ["late"])
        XCTAssertEqual(sections[5].events.map(\.id), ["finished"])
    }

    func testEmptySectionsAreOmittedAndStartingSoonIncludesThreeHours() {
        let now = utcDate(2026, 12, 27, 14, 0)
        let calendar = newYorkCalendar()
        let exactlyThreeHours = makeGame(id: "exact", title: "Exact", start: now.addingTimeInterval(3 * 3600))
        let pastThreeHours = makeGame(id: "after", title: "After", start: now.addingTimeInterval(3 * 3600 + 1))
        let sections = GameSections.build(
            events: [exactlyThreeHours, pastThreeHours],
            favorites: [],
            matches: [:],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(sections.map(\.title), ["Starting Soon", "Today 12:00 PM · 1 game"])
        XCTAssertEqual(sections[0].events.map(\.id), ["exact"])
        XCTAssertEqual(sections[1].events.map(\.id), ["after"])
        XCTAssertTrue(GameSections.build(events: [], favorites: [], matches: [:], now: now, calendar: calendar).isEmpty)
    }

    func testEventAppearsOnce() {
        let now = utcDate(2026, 12, 27, 14, 0)
        let calendar = newYorkCalendar()
        let chiefs = team("Kansas City Chiefs", "Chiefs", "KC")
        let bills = team("Buffalo Bills", "Bills", "BUF")
        let favoriteLive = makeGame(
            id: "favorite-live",
            title: "Bills at Chiefs",
            start: utcDate(2026, 12, 27, 13, 0),
            state: "in",
            teams: [bills, chiefs]
        )
        let favoriteSoon = makeGame(
            id: "favorite-soon",
            title: "Chiefs Soon",
            start: utcDate(2026, 12, 27, 16, 0),
            teams: [bills, chiefs]
        )
        let sameNameOtherSport = makeGame(
            id: "same-name-nba",
            title: "Same Name NBA",
            sport: .nba,
            league: "NBA",
            start: utcDate(2026, 12, 27, 18, 0),
            teams: [team("Kansas City Chiefs", "Chiefs", "KC"), team("Other Team", "Other", "OTH")]
        )
        let live = makeGame(id: "live", title: "Live", start: utcDate(2026, 12, 27, 13, 30), state: "in")
        let events = [favoriteLive, favoriteSoon, sameNameOtherSport, live]
        let favorites: Set<FavoriteTeam> = [FavoriteTeam(sport: .nfl, name: "Kansas City Chiefs")]
        let sections = GameSections.build(events: events, favorites: favorites, matches: [:], now: now, calendar: calendar)
        let allIDs = sections.flatMap { $0.events.map(\.id) }
        XCTAssertEqual(allIDs.count, events.count)
        XCTAssertEqual(Set(allIDs).count, events.count)
        XCTAssertEqual(sections[0].title, "Favorites")
        XCTAssertEqual(sections[0].events.map(\.id), ["favorite-live"])
        XCTAssertFalse(sections[0].events.contains { $0.id == "same-name-nba" })
        let soon = sections.first { $0.id == "starting-soon" }
        XCTAssertEqual(soon?.events.map(\.id), ["favorite-soon"])
        let kickoff = sections.first { $0.events.contains { $0.id == "same-name-nba" } }
        XCTAssertEqual(kickoff?.events.map(\.id), ["same-name-nba"])
    }

    func testFavoritesShowsLiveGameOtherwiseNextUnfinishedGamePerTeam() {
        let now = utcDate(2026, 12, 28, 14, 0)
        let calendar = newYorkCalendar()
        let chiefs = team("Kansas City Chiefs", "Chiefs", "KC")
        let broncos = team("Denver Broncos", "Broncos", "DEN")
        let bills = team("Buffalo Bills", "Bills", "BUF")
        let raiders = team("Las Vegas Raiders", "Raiders", "LV")
        let lakers = team("Los Angeles Lakers", "Lakers", "LAL")
        let celtics = team("Boston Celtics", "Celtics", "BOS")
        let heat = team("Miami Heat", "Heat", "MIA")
        let avalanche = team("Colorado Avalanche", "Avalanche", "COL")
        let stars = team("Dallas Stars", "Stars", "DAL")

        let events = [
            makeGame(id: "kc-finished", title: "Bills at Chiefs", start: now.addingTimeInterval(-3 * 3600), state: "post", teams: [bills, chiefs]),
            makeGame(id: "kc-live", title: "Chiefs at Broncos", start: now.addingTimeInterval(2 * 3600), state: "in", status: "Q2", teams: [chiefs, broncos]),
            makeGame(id: "kc-next", title: "Raiders at Chiefs", start: now.addingTimeInterval(30 * 60), teams: [raiders, chiefs]),
            makeGame(id: "kc-later", title: "Chiefs Later", start: now.addingTimeInterval(30 * 3600), teams: [chiefs, broncos]),
            makeGame(id: "lal-finished", title: "Heat at Lakers", sport: .nba, league: "NBA", start: now.addingTimeInterval(-5 * 3600), state: "post", teams: [heat, lakers]),
            makeGame(id: "lal-next", title: "Celtics at Lakers", sport: .nba, league: "NBA", start: now.addingTimeInterval(3600), teams: [celtics, lakers]),
            makeGame(id: "lal-later", title: "Lakers Later", sport: .nba, league: "NBA", start: now.addingTimeInterval(26 * 3600), teams: [lakers, heat]),
            makeGame(id: "bos-later", title: "Celtics Later", sport: .nba, league: "NBA", start: now.addingTimeInterval(30 * 3600), teams: [celtics, heat]),
            makeGame(id: "avs-live", title: "Stars at Avalanche", sport: .nhl, league: "NHL", start: now.addingTimeInterval(1800), state: "in", status: "2nd", teams: [stars, avalanche])
        ]
        let favorites: Set<FavoriteTeam> = [
            FavoriteTeam(sport: .nfl, name: "Kansas City Chiefs"),
            FavoriteTeam(sport: .nba, name: "Los Angeles Lakers"),
            FavoriteTeam(sport: .nba, name: "Boston Celtics"),
            FavoriteTeam(sport: .nhl, name: "Colorado Avalanche")
        ]
        let sections = GameSections.build(events: events, favorites: favorites, matches: [:], now: now, calendar: calendar)

        let favoritesSection = sections.first { $0.id == "favorites" }
        XCTAssertEqual(favoritesSection?.events.map(\.id), ["avs-live", "kc-live", "lal-next"])
        XCTAssertNil(sections.first { $0.id == "live" })
        XCTAssertEqual(sections.first { $0.id == "starting-soon" }?.events.map(\.id), ["kc-next"])
        let finished = sections.first { $0.id == "finished" }
        XCTAssertEqual(finished?.events.map(\.id), ["kc-finished", "lal-finished"])
        let allIDs = sections.flatMap { $0.events.map(\.id) }
        XCTAssertEqual(allIDs.count, events.count)
        XCTAssertEqual(Set(allIDs).count, events.count)
        XCTAssertEqual(
            Set(allIDs).subtracting(["avs-live", "kc-live", "lal-next", "kc-next", "kc-finished", "lal-finished"]),
            ["kc-later", "lal-later", "bos-later"]
        )
    }

    func testFavoritesSectionOmittedWhenOnlyFinishedGamesExistForFavorites() {
        let now = utcDate(2026, 12, 28, 14, 0)
        let calendar = newYorkCalendar()
        let chiefs = team("Kansas City Chiefs", "Chiefs", "KC")
        let bills = team("Buffalo Bills", "Bills", "BUF")
        let finished = makeGame(id: "kc-finished", title: "Bills at Chiefs", start: now.addingTimeInterval(-3 * 3600), state: "post", teams: [bills, chiefs])
        let sections = GameSections.build(
            events: [finished],
            favorites: [FavoriteTeam(sport: .nfl, name: "Kansas City Chiefs")],
            matches: [:],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(sections.map(\.id), ["finished"])
        XCTAssertEqual(sections.first?.events.map(\.id), ["kc-finished"])
    }

    func testGamesWithConfirmedFeedsComeFirstWithinSection() {
        let now = utcDate(2026, 12, 27, 14, 0)
        let calendar = newYorkCalendar()
        let start = utcDate(2026, 12, 29, 1, 0)
        let alpha = makeGame(id: "alpha", title: "Alpha Game", start: start)
        let bravo = makeGame(id: "bravo", title: "Bravo Game", start: start)
        let charlie = makeGame(id: "charlie", title: "Charlie Game", start: start)
        let aardvark = makeGame(id: "aardvark", title: "Aardvark Game", start: start)
        let matches: [String: [MatchedFeed]] = [
            "bravo": [testFeed(id: 2, tier: .confirmed)],
            "aardvark": [testFeed(id: 4, tier: .confirmed)],
            "alpha": [testFeed(id: 1, tier: .possible)]
        ]
        let sections = GameSections.build(
            events: [charlie, alpha, bravo, aardvark],
            favorites: [],
            matches: matches,
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(sections.first?.events.map(\.id), ["aardvark", "bravo", "alpha", "charlie"])
    }

    func testOrderingInsideSectionAndFinishedNewestFirst() {
        let now = utcDate(2026, 12, 27, 14, 0)
        let calendar = newYorkCalendar()
        let kickoff = utcDate(2026, 12, 27, 18, 0)
        let ncaab = makeGame(id: "ncaab", title: "A", sport: .ncaab, league: "College Basketball", start: kickoff)
        let nfl = makeGame(id: "nfl", title: "B", sport: .nfl, league: "NFL", start: kickoff)
        let nhl = makeGame(id: "nhl", title: "C", sport: .nhl, league: "NHL", start: kickoff)
        let nba = makeGame(id: "nba", title: "D", sport: .nba, league: "NBA", start: kickoff)
        let ncaaf = makeGame(id: "ncaaf", title: "E", sport: .ncaaf, league: "College Football", start: kickoff)
        let olderFinished = makeGame(id: "older-finished", title: "Old", start: utcDate(2026, 12, 26, 18, 0), state: "post")
        let newerFinished = makeGame(id: "newer-finished", title: "New", start: utcDate(2026, 12, 26, 21, 0), state: "post")
        let sections = GameSections.build(
            events: [ncaab, nfl, nhl, nba, ncaaf, olderFinished, newerFinished],
            favorites: [],
            matches: [:],
            now: now,
            calendar: calendar
        )
        let kickoffSection = sections.first { $0.title == "Today 1:00 PM · 5 games" }
        XCTAssertEqual(kickoffSection?.events.map(\.id), ["nfl", "ncaaf", "nba", "nhl", "ncaab"])
        let finished = sections.last
        XCTAssertEqual(finished?.title, "Finished")
        XCTAssertEqual(finished?.events.map(\.id), ["newer-finished", "older-finished"])
    }

    func testSectionIDsStayStableAcrossRefreshes() {
        let now = utcDate(2026, 12, 27, 14, 0)
        let calendar = newYorkCalendar()
        let start = utcDate(2026, 12, 27, 18, 0)
        let first = (0..<6).map { makeGame(id: "first-\($0)", title: "First \($0)", start: start) }
        let second = (0..<5).map { makeGame(id: "second-\($0)", title: "Second \($0)", start: start) }
        let sections1 = GameSections.build(events: first, favorites: [], matches: [:], now: now, calendar: calendar)
        let sections2 = GameSections.build(events: second, favorites: [], matches: [:], now: now, calendar: calendar)
        XCTAssertEqual(sections1.first?.id, sections2.first?.id)
        XCTAssertEqual(sections1.first?.title, "Today 1:00 PM · 6 games")
        XCTAssertEqual(sections2.first?.title, "Today 1:00 PM · 5 games")
    }

    func testKickoffTitlesUseTodayTomorrowWeekdayAndDate() {
        let calendar = newYorkCalendar()
        let now = utcDate(2026, 12, 27, 14, 0) // Sun Dec 27, 9:00 AM in New York
        func local(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        }
        let events = [
            makeGame(id: "today-1", title: "Today A", start: local(2026, 12, 27, 13, 0)),
            makeGame(id: "today-2", title: "Today B", start: local(2026, 12, 27, 13, 0)),
            makeGame(id: "tomorrow", title: "Tomorrow", start: local(2026, 12, 28, 13, 0)),
            makeGame(id: "two-days", title: "Two Days", start: local(2026, 12, 29, 19, 0)),
            makeGame(id: "six-days", title: "Six Days", start: local(2027, 1, 2, 13, 0)),
            makeGame(id: "seven-days", title: "Seven Days", start: local(2027, 1, 3, 13, 0)),
            makeGame(id: "eight-1", title: "Eight A", start: local(2027, 1, 4, 19, 0)),
            makeGame(id: "eight-2", title: "Eight B", start: local(2027, 1, 4, 19, 0)),
            makeGame(id: "eight-3", title: "Eight C", start: local(2027, 1, 4, 19, 0))
        ]
        let sections = GameSections.build(events: events, favorites: [], matches: [:], now: now, calendar: calendar)
        XCTAssertEqual(sections.map(\.title), [
            "Today 1:00 PM · 2 games",
            "Tomorrow 1:00 PM · 1 game",
            "Tue 7:00 PM · 1 game",
            "Sat 1:00 PM · 1 game",
            "Sun Jan 3, 1:00 PM · 1 game",
            "Mon Jan 4, 7:00 PM · 3 games"
        ])
        XCTAssertEqual(sections[0].id, "kickoff-2026-12-27-13-00")
        XCTAssertEqual(sections[5].id, "kickoff-2027-01-04-19-00")
        XCTAssertEqual(sections.map(\.id).count, Set(sections.map(\.id)).count)
    }

    func testSectionBuildHandles900EventsQuickly() {
        let now = utcDate(2026, 12, 27, 14, 0)
        let calendar = newYorkCalendar()
        let sports: [Sport] = [.nfl, .ncaaf, .nba, .nhl, .ncaab, .soccer, .ufc, .mlb, .racing, .other]
        var events: [SportsEvent] = []
        events.reserveCapacity(900)
        for index in 0..<900 {
            let state: String = index % 17 == 0 ? "in" : (index % 23 == 0 ? "post" : "pre")
            let start = now.addingTimeInterval(Double(index % 300) * 600 - 3600)
            let sport = sports[index % sports.count]
            events.append(makeGame(
                id: "perf-\(index)",
                title: "Game \(index)",
                sport: sport,
                league: sport.rawValue,
                start: start,
                state: state,
                teams: [team("Team A\(index)", "A\(index)", "A\(index)"), team("Team B\(index)", "B\(index)", "B\(index)")]
            ))
        }
        let favorites: Set<FavoriteTeam> = [
            FavoriteTeam(sport: .nfl, name: "Team A0"),
            FavoriteTeam(sport: .nba, name: "Team A2")
        ]
        let started = Date()
        let sections = GameSections.build(events: events, favorites: favorites, matches: [:], now: now, calendar: calendar)
        let elapsed = Date().timeIntervalSince(started)
        print("Section build for 900 events took \(elapsed) seconds")
        XCTAssertLessThan(elapsed, 2.0)
        let allIDs = sections.flatMap { $0.events.map(\.id) }
        XCTAssertEqual(allIDs.count, 900)
        XCTAssertEqual(Set(allIDs).count, 900)
        XCTAssertEqual(sections.map(\.id).count, Set(sections.map(\.id)).count)
        XCTAssertFalse(sections.contains { $0.events.isEmpty })
    }

    // MARK: - Favorites and schedule cache

    @MainActor
    func testFavoritesStoredAsJSONAndSurviveDisconnect() throws {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        let favorite = FavoriteTeam(sport: .nfl, name: "Kansas City Chiefs")
        let model = AppModel(defaults: defaults)
        model.toggleFavorite(favorite)
        XCTAssertTrue(model.favorites.contains(favorite))
        let data = try XCTUnwrap(defaults.data(forKey: "favoriteTeams"))
        let saved = try JSONDecoder().decode([FavoriteTeam].self, from: data)
        XCTAssertEqual(saved, [favorite])

        let reloaded = AppModel(defaults: defaults)
        XCTAssertTrue(reloaded.favorites.contains(favorite))

        reloaded.disconnect()
        XCTAssertTrue(reloaded.favorites.contains(favorite))
        let afterDisconnect = AppModel(defaults: defaults)
        XCTAssertTrue(afterDisconnect.favorites.contains(favorite))

        afterDisconnect.toggleFavorite(favorite)
        XCTAssertTrue(afterDisconnect.favorites.isEmpty)
        let removed = AppModel(defaults: defaults)
        XCTAssertTrue(removed.favorites.isEmpty)
    }

    func testScheduleCacheMovesToFile() async throws {
        let (defaults, name) = makeDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBrowserTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }

        let event = makeGame(
            id: "cached-event",
            title: "Cached Game",
            start: utcDate(2026, 12, 27, 18, 0),
            teams: [team("Away Team", "Away", "AWY"), team("Home Team", "Home", "HOM")]
        )
        let refresh = utcDate(2026, 12, 27, 12, 0)
        defaults.set(2, forKey: "scheduleWindowVersion")
        defaults.set(try JSONEncoder().encode([event]), forKey: "scheduleEvents")
        defaults.set(refresh, forKey: "lastScheduleRefresh")

        let store = ScheduleCacheStore(directory: directory, defaultsBox: ScheduleDefaultsBox(defaults))
        let migrated = await store.load()
        XCTAssertEqual(migrated.events, [event])
        XCTAssertEqual(migrated.lastRefresh, refresh)
        XCTAssertNil(defaults.object(forKey: "scheduleEvents"))
        XCTAssertNil(defaults.object(forKey: "lastScheduleRefresh"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

        // Second load comes from the file, not from UserDefaults.
        let fromFile = await ScheduleCacheStore(
            directory: directory,
            defaultsBox: ScheduleDefaultsBox(defaults)
        ).load()
        XCTAssertEqual(fromFile.events, [event])

        // A broken cache file means an empty schedule and never crashes.
        try Data("not valid json".utf8).write(to: store.fileURL)
        let broken = await ScheduleCacheStore(
            directory: directory,
            defaultsBox: ScheduleDefaultsBox(defaults)
        ).load()
        XCTAssertTrue(broken.events.isEmpty)
        XCTAssertNil(broken.lastRefresh)
    }

    @MainActor
    func testLaunchShowsCachedScheduleFromFile() async {
        let (defaults, name) = makeDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBrowserTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }

        let event = makeGame(id: "launch-event", title: "Launch Game", start: utcDate(2026, 12, 27, 18, 0))
        let refresh = utcDate(2026, 12, 27, 12, 0)
        defaults.set(2, forKey: "scheduleWindowVersion")
        let store = ScheduleCacheStore(directory: directory, defaultsBox: ScheduleDefaultsBox(defaults))
        await store.save(events: [event], lastRefresh: refresh)

        let model = AppModel(defaults: defaults, scheduleStore: store)
        await model.loadCachedScheduleIfNeeded()
        XCTAssertEqual(model.events, [event])
        XCTAssertEqual(model.lastScheduleRefresh, refresh)

        // Legacy UserDefaults data is loaded at launch too, then removed.
        let legacyDefaults = makeDefaults()
        let legacyDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("GameBrowserTests-\(UUID().uuidString)", isDirectory: true)
        defer {
            legacyDefaults.defaults.removePersistentDomain(forName: legacyDefaults.name)
            try? FileManager.default.removeItem(at: legacyDirectory)
        }
        let legacyEvent = makeGame(id: "legacy-event", title: "Legacy Game", start: utcDate(2026, 12, 27, 20, 0))
        legacyDefaults.defaults.set(try! JSONEncoder().encode([legacyEvent]), forKey: "scheduleEvents")
        legacyDefaults.defaults.set(2, forKey: "scheduleWindowVersion")
        let legacyStore = ScheduleCacheStore(
            directory: legacyDirectory,
            defaultsBox: ScheduleDefaultsBox(legacyDefaults.defaults)
        )
        let legacyModel = AppModel(defaults: legacyDefaults.defaults, scheduleStore: legacyStore)
        await legacyModel.loadCachedScheduleIfNeeded()
        XCTAssertEqual(legacyModel.events, [legacyEvent])
        XCTAssertNil(legacyDefaults.defaults.object(forKey: "scheduleEvents"))
        XCTAssertNil(legacyDefaults.defaults.object(forKey: "lastScheduleRefresh"))
    }

    // MARK: - College team locations

    func testOldCachedScheduleTeamWithoutLocationDecodes() throws {
        let json = #"{"name":"Mississippi State Bulldogs","shortName":"Mississippi St","abbreviation":"MSST"}"#
        let team = try JSONDecoder().decode(SportsTeam.self, from: Data(json.utf8))
        XCTAssertEqual(team.name, "Mississippi State Bulldogs")
        XCTAssertEqual(team.shortName, "Mississippi St")
        XCTAssertEqual(team.abbreviation, "MSST")
    }
}
