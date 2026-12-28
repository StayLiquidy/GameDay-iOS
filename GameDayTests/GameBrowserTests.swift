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

        // This is the JSON an older build wrote: no new sports and no version field.
        let oldJSON = #"{"countries":["US"],"sports":["NFL","NBA","Other"],"keepUnlabeled":true}"#
        defaults.set(Data(oldJSON.utf8), forKey: "smartConfig")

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
}
