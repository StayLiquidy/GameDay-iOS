import XCTest
@testable import GameDay

final class GameMatcherTests: XCTestCase {
    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func matchChannel(
        id: Int,
        name: String,
        category: String = "US NFL",
        added: Date? = SundaySlateFixture.now,
        guideTitle: String? = nil
    ) -> MatchChannel {
        MatchChannel(
            channel: LiveChannel(
                streamID: id,
                name: name,
                categoryID: "1",
                addedTimestamp: added.map { Int($0.timeIntervalSince1970) }
            ),
            categoryName: category,
            guideTitle: guideTitle
        )
    }

    private func team(_ name: String, _ shortName: String, _ abbreviation: String) -> SportsTeam {
        SportsTeam(name: name, shortName: shortName, abbreviation: abbreviation)
    }

    private func event(
        id: String = "event",
        title: String = "Test Game",
        sport: Sport = .nfl,
        league: String = "NFL",
        start: Date = SundaySlateFixture.now,
        teams: [SportsTeam],
        broadcasts: [String] = []
    ) -> SportsEvent {
        SportsEvent(
            id: id,
            title: title,
            sport: sport,
            league: league,
            start: start,
            status: "Scheduled",
            state: "pre",
            teams: teams,
            broadcasts: broadcasts,
            score: nil
        )
    }

    func testSundaySlateFirstFeedIsUSGamePass() {
        let index = SundaySlateFixture.makeIndex()
        let expectedPrefixes: [String: String] = [
            "tb-atl": "NFL Game Pass 1 :",
            "cle-bal": "NFL Game Pass 2 :",
            "ne-nyj": "NFL Game Pass 3 :",
            "lac-mia": "NFL Game Pass 4 :",
            "ari-no": "NFL Game Pass 5 :",
            "car-pit": "NFL Game Pass 6 :",
            "ten-lv": "NFL Game Pass 7 :",
            "sf-kc": "NFL Game Pass 8 :",
            "jax-dal": "NFL Game Pass 9 :"
        ]
        XCTAssertEqual(expectedPrefixes.count, 9)
        for event in SundaySlateFixture.events {
            let feeds = index.feeds(
                for: event,
                among: SundaySlateFixture.events,
                preferredCountries: SmartSelectionConfig.default.countries
            )
            guard let first = feeds.first else {
                XCTFail("No feeds for \(event.title)")
                continue
            }
            XCTAssertEqual(first.tier, .confirmed, event.title)
            let expected = expectedPrefixes[event.id] ?? ""
            XCTAssertTrue(
                first.channel.name.hasPrefix(expected),
                "\(event.title) chose \(first.channel.name), expected \(expected)"
            )
        }
    }

    func testSundaySlateHasNoCrossGameFeeds() {
        let index = SundaySlateFixture.makeIndex()
        let events = SundaySlateFixture.events
        for event in events {
            let feeds = index.feeds(
                for: event,
                among: events,
                preferredCountries: SmartSelectionConfig.default.countries
            )
            XCTAssertFalse(feeds.isEmpty, event.title)
            let eventWords = event.teams.map { SportsText.normalize($0.shortName) }
            for feed in feeds {
                let label = ChannelLabelParser.parse(
                    feed.channel.name,
                    labelUpdatedAt: feed.channel.labelUpdatedAt,
                    now: SundaySlateFixture.now
                )
                XCTAssertFalse(label.hasEnded, "\(event.title) offered ended \(feed.channel.name)")
                XCTAssertFalse(label.isPlaceholder, "\(event.title) offered placeholder \(feed.channel.name)")
                let text = " \(SportsText.normalize(feed.channel.name)) "
                let eventHits = eventWords.filter { !$0.isEmpty && text.contains(" \($0) ") }.count
                for other in events where other.id != event.id {
                    let otherWords = other.teams.map { SportsText.normalize($0.shortName) }
                    let otherHits = otherWords.filter { !$0.isEmpty && text.contains(" \($0) ") }.count
                    if otherHits == 2 && eventHits == 0 {
                        XCTFail("\(event.title) offered \(feed.channel.name) which names \(other.title)")
                    }
                }
            }
        }
    }

    func testEndedAndWrongDateFeedsAreRejected() {
        let index = SundaySlateFixture.makeIndex()
        let events = SundaySlateFixture.events
        guard let event = events.first(where: { $0.id == "tb-atl" }) else {
            return XCTFail("Missing slate event")
        }
        let feeds = index.feeds(
            for: event,
            among: events,
            preferredCountries: SmartSelectionConfig.default.countries
        )
        let names = feeds.map(\.channel.name)
        XCTAssertFalse(names.contains { $0.lowercased().hasPrefix("end") })
        XCTAssertFalse(names.contains { $0.contains("NZ-DAZN 18") })
        XCTAssertFalse(names.contains { $0.contains("End | Buccaneers vs. Falcons") })

        let badChannels = [
            matchChannel(id: 90_101, name: "End | Buccaneers vs. Falcons | all | PRIME-CA", category: "|CA| Sports"),
            matchChannel(id: 90_102, name: "End | Tampa Bay Buccaneers - Carolina Panthers | All | FI", category: "|FI| Sports"),
            matchChannel(
                id: 90_103,
                name: "NZ-DAZN 18 HD (D): NFL Game Pass| Falcons @ Buccaneers| Sun 27 Oct 17:00",
                category: "|NZ| Sports"
            )
        ]
        let badIndex = ChannelMatchIndex(channels: badChannels, programmes: [:], now: SundaySlateFixture.now)
        let badFeeds = badIndex.feeds(for: event, among: [event], preferredCountries: ["US"])
        XCTAssertTrue(badFeeds.isEmpty)
    }

    func testCaribbeanChannelsDoNotMatchPanthers() {
        let events = SundaySlateFixture.events
        guard let event = events.first(where: { $0.id == "car-pit" }) else {
            return XCTFail("Missing Panthers event")
        }
        let index = SundaySlateFixture.makeIndex()
        let feeds = index.feeds(
            for: event,
            among: events,
            preferredCountries: SmartSelectionConfig.default.countries
        )
        let caribbean = SundaySlateFixture.matchChannels.filter { $0.categoryName.contains("CARRIBEAN") }
        XCTAssertFalse(caribbean.isEmpty)
        for channel in caribbean {
            XCTAssertFalse(
                feeds.contains { $0.channel.id == channel.channel.id },
                "Caribbean channel matched Panthers: \(channel.channel.name)"
            )
        }
        let direct = ChannelMatchIndex(channels: caribbean, programmes: [:], now: SundaySlateFixture.now)
        XCTAssertTrue(direct.feeds(for: event, among: events, preferredCountries: ["US"]).isEmpty)
    }

    func testLocalStationMatchesListedNetwork() {
        let events = SundaySlateFixture.events
        guard let jetsEvent = events.first(where: { $0.id == "ne-nyj" }),
              let falconsEvent = events.first(where: { $0.id == "tb-atl" }) else {
            return XCTFail("Missing slate events")
        }
        let index = SundaySlateFixture.makeIndex()
        let jetsFeeds = index.feeds(
            for: jetsEvent,
            among: events,
            preferredCountries: SmartSelectionConfig.default.countries
        )
        let wcbs = jetsFeeds.first { $0.channel.name.contains("(WCBS)") }
        XCTAssertEqual(wcbs?.tier, .likely)

        let falconsFeeds = index.feeds(
            for: falconsEvent,
            among: events,
            preferredCountries: SmartSelectionConfig.default.countries
        )
        XCTAssertFalse(falconsFeeds.contains {
            $0.channel.name.contains("(WAGA)") && $0.tier >= .likely
        })
    }

    func testSharedNetworkIsNotLikelyForSimultaneousGames() {
        let events = SundaySlateFixture.events
        let cbsGames = events.filter { $0.broadcasts.contains("CBS") && $0.start == Date(timeIntervalSince1970: 1_798_394_400) }
        XCTAssertEqual(cbsGames.count, 3)
        let channel = matchChannel(id: 90_201, name: "US CBS", category: "US Sports")
        let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: SundaySlateFixture.now)
        for game in cbsGames {
            let feeds = index.feeds(for: game, among: events, preferredCountries: ["US"])
            XCTAssertFalse(
                feeds.contains { $0.channel.id == channel.channel.id && $0.tier >= .likely },
                "Shared CBS network was likely for \(game.title)"
            )
        }
    }

    func testExclusiveNationalNetworkIsLikely() {
        let ravens = team("Baltimore Ravens", "Ravens", "BAL")
        let bengals = team("Cincinnati Bengals", "Bengals", "CIN")
        let nflGame = event(
            id: "espn-game",
            title: "Baltimore Ravens at Cincinnati Bengals",
            start: SundaySlateFixture.now,
            teams: [ravens, bengals],
            broadcasts: ["ESPN"]
        )
        let otherGame = event(
            id: "other-game",
            title: "Cleveland Browns at Pittsburgh Steelers",
            start: SundaySlateFixture.now.addingTimeInterval(3600),
            teams: [team("Cleveland Browns", "Browns", "CLE"), team("Pittsburgh Steelers", "Steelers", "PIT")],
            broadcasts: ["CBS"]
        )
        let channel = matchChannel(id: 90_301, name: "US ESPN", category: "US Sports")
        let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: SundaySlateFixture.now)
        let feeds = index.feeds(for: nflGame, among: [nflGame, otherGame], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first?.channel.id, channel.channel.id)
        XCTAssertEqual(feeds.first?.tier, .likely)
    }

    func testStreamingServiceIsNotNetworkEvidence() {
        let ravens = team("Baltimore Ravens", "Ravens", "BAL")
        let bengals = team("Cincinnati Bengals", "Bengals", "CIN")
        let espnPlusGame = event(
            id: "espn-plus-game",
            title: "Baltimore Ravens at Cincinnati Bengals",
            start: SundaySlateFixture.now,
            teams: [ravens, bengals],
            broadcasts: ["ESPN+"]
        )
        let espnGame = event(
            id: "espn-game",
            title: "Baltimore Ravens at Cincinnati Bengals",
            start: SundaySlateFixture.now,
            teams: [ravens, bengals],
            broadcasts: ["ESPN"]
        )
        let channel = matchChannel(id: 90_302, name: "US ESPN+", category: "US Sports")
        let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: SundaySlateFixture.now)
        XCTAssertTrue(index.feeds(for: espnPlusGame, among: [espnPlusGame], preferredCountries: ["US"]).isEmpty)
        let espnFeeds = index.feeds(for: espnGame, among: [espnGame], preferredCountries: ["US"])
        XCTAssertFalse(espnFeeds.contains { $0.tier >= .likely })
    }

    func testTexasDoesNotMatchTexasTech() {
        let texas = team("Texas Longhorns", "Texas", "TEX")
        let oklahoma = team("Oklahoma Sooners", "Oklahoma", "OU")
        let texasTech = team("Texas Tech Red Raiders", "Texas Tech", "TTU")
        let baylor = team("Baylor Bears", "Baylor", "BAY")
        let texasEvent = event(
            id: "texas-game",
            title: "Texas Longhorns vs Oklahoma Sooners",
            sport: .ncaaf,
            league: "College Football",
            teams: [texas, oklahoma],
            broadcasts: ["ESPN"]
        )
        let techEvent = event(
            id: "tech-game",
            title: "Texas Tech Red Raiders vs Baylor Bears",
            sport: .ncaaf,
            league: "College Football",
            teams: [texasTech, baylor],
            broadcasts: ["ESPN"]
        )
        let techLabel = matchChannel(
            id: 90_401,
            name: "Texas Tech Red Raiders @ Dec 27 1:00 PM :ESPN 01",
            category: "College Football"
        )
        let texasLabel = matchChannel(
            id: 90_402,
            name: "Texas Longhorns vs Oklahoma Sooners @ Dec 27 1:00 PM :ESPN 02",
            category: "College Football"
        )
        let index = ChannelMatchIndex(
            channels: [techLabel, texasLabel],
            programmes: [:],
            now: SundaySlateFixture.now
        )
        let feeds = index.feeds(for: texasEvent, among: [texasEvent, techEvent], preferredCountries: ["US"])
        XCTAssertFalse(feeds.contains { $0.channel.id == techLabel.channel.id })
        XCTAssertTrue(feeds.contains { $0.channel.id == texasLabel.channel.id && $0.tier == .confirmed })
    }

    func testJetsStationDoesNotConfirmGiantsGame() {
        let giants = team("New York Giants", "Giants", "NYG")
        let jets = team("New York Jets", "Jets", "NYJ")
        let giantsGame = event(
            id: "giants-jets",
            title: "New York Giants vs New York Jets",
            teams: [giants, jets],
            broadcasts: ["CBS"]
        )
        guard let wcbs = SundaySlateFixture.matchChannels.first(where: { $0.channel.name.contains("(WCBS)") }) else {
            return XCTFail("Missing WCBS station label")
        }
        let index = ChannelMatchIndex(channels: [wcbs], programmes: [:], now: SundaySlateFixture.now)
        let feeds = index.feeds(for: giantsGame, among: [giantsGame], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first?.tier, .likely)
        XCTAssertNotEqual(feeds.first?.tier, .confirmed)
    }

    func testAbbreviationsNeedVersus() {
        let added = SundaySlateFixture.now
        let giantsGame = event(
            id: "nyg-det",
            title: "New York Giants at Detroit Lions",
            teams: [team("New York Giants", "Giants", "NYG"), team("Detroit Lions", "Lions", "DET")],
            broadcasts: ["FOX"]
        )
        let good = matchChannel(id: 90_501, name: "NYG @ DET", category: "NFL", added: added)
        let dash = matchChannel(id: 90_502, name: "NYG - DET", category: "NFL", added: added)
        let noSeparator = matchChannel(id: 90_503, name: "NYG DET", category: "NFL", added: added)
        let onlyOne = matchChannel(id: 90_504, name: "NYG", category: "NFL", added: added)
        let index = ChannelMatchIndex(
            channels: [good, dash, noSeparator, onlyOne],
            programmes: [:],
            now: SundaySlateFixture.now
        )
        let feeds = index.feeds(for: giantsGame, among: [giantsGame], preferredCountries: ["US"])
        let ids = Set(feeds.map(\.channel.id))
        XCTAssertTrue(ids.contains(good.channel.id))
        XCTAssertTrue(ids.contains(dash.channel.id))
        XCTAssertFalse(ids.contains(noSeparator.channel.id))
        XCTAssertFalse(ids.contains(onlyOne.channel.id))
        XCTAssertEqual(feeds.first { $0.channel.id == good.channel.id }?.tier, .confirmed)

        let sfGame = event(
            id: "sf-kc",
            title: "San Francisco 49ers at Kansas City Chiefs",
            teams: [team("San Francisco 49ers", "49ers", "SF"), team("Kansas City Chiefs", "Chiefs", "KC")],
            broadcasts: ["CBS"]
        )
        let twoLetter = matchChannel(id: 90_505, name: "SF at KC", category: "NFL", added: added)
        let twoLetterIndex = ChannelMatchIndex(channels: [twoLetter], programmes: [:], now: SundaySlateFixture.now)
        XCTAssertEqual(
            twoLetterIndex.feeds(for: sfGame, among: [sfGame], preferredCountries: ["US"]).first?.tier,
            .confirmed
        )
    }

    func testGuideNamesBothTeamsAtGameTime() {
        let ravens = team("Baltimore Ravens", "Ravens", "BAL")
        let bengals = team("Cincinnati Bengals", "Bengals", "CIN")
        let start = SundaySlateFixture.now.addingTimeInterval(3600)
        let nflGame = event(
            id: "guide-game",
            title: "Baltimore Ravens at Cincinnati Bengals",
            start: start,
            teams: [ravens, bengals],
            broadcasts: ["CBS"]
        )
        let channel = matchChannel(id: 90_601, name: "Sunday Ticket 1", category: "NFL Sunday Ticket", added: nil)
        let programme = GuideProgramme(
            channelID: "guide-1",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(2 * 3600),
            title: "NFL Football",
            subtitle: "Baltimore Ravens at",
            description: "Cincinnati Bengals",
            iconURL: nil
        )
        let index = ChannelMatchIndex(
            channels: [channel],
            programmes: [channel.channel.id: [programme]],
            now: SundaySlateFixture.now
        )
        let feeds = index.feeds(for: nflGame, among: [nflGame], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first?.tier, .confirmed)
        XCTAssertEqual(feeds.first?.confidence, 98)
        XCTAssertEqual(feeds.first?.reason, "TV guide matches both teams")
    }

    func testGuideOutsideWindowIgnored() {
        let ravens = team("Baltimore Ravens", "Ravens", "BAL")
        let bengals = team("Cincinnati Bengals", "Bengals", "CIN")
        let start = SundaySlateFixture.now.addingTimeInterval(3600)
        let nflGame = event(
            id: "guide-game",
            title: "Baltimore Ravens at Cincinnati Bengals",
            start: start,
            teams: [ravens, bengals],
            broadcasts: ["CBS"]
        )
        let channel = matchChannel(id: 90_602, name: "Sunday Ticket 2", category: "NFL Sunday Ticket", added: nil)
        let early = GuideProgramme(
            channelID: "guide-2",
            start: start.addingTimeInterval(-3 * 3600),
            stop: start.addingTimeInterval(-45 * 60),
            title: "Baltimore Ravens at Cincinnati Bengals",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let late = GuideProgramme(
            channelID: "guide-2",
            start: start.addingTimeInterval(3 * 3600 + 60),
            stop: start.addingTimeInterval(5 * 3600),
            title: "Baltimore Ravens at Cincinnati Bengals",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let index = ChannelMatchIndex(
            channels: [channel],
            programmes: [channel.channel.id: [early, late]],
            now: SundaySlateFixture.now
        )
        let feeds = index.feeds(for: nflGame, among: [nflGame], preferredCountries: ["US"])
        XCTAssertTrue(feeds.isEmpty)
    }

    func testPreferredCountryThenEnglishThenQuality() {
        let eventStart = utc(2026, 12, 27, 18, 0)
        let panthers = team("Carolina Panthers", "Panthers", "CAR")
        let steelers = team("Pittsburgh Steelers", "Steelers", "PIT")
        let game = event(
            id: "car-pit",
            title: "Carolina Panthers at Pittsburgh Steelers",
            start: eventStart,
            teams: [panthers, steelers],
            broadcasts: ["FOX"]
        )
        let added = utc(2026, 12, 27, 18, 30)
        let foreign = matchChannel(
            id: 90_701,
            name: "A Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|FR| NFL",
            added: added
        )
        let usLive = matchChannel(
            id: 90_702,
            name: "Z Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|US| NFL",
            added: added
        )
        let caFrench = matchChannel(
            id: 90_703,
            name: "A2 (En Francais) Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|CA| NFL",
            added: added
        )
        let caEnglish = matchChannel(
            id: 90_704,
            name: "Z2 Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|CA| NFL",
            added: added
        )
        let usFHD = matchChannel(
            id: 90_705,
            name: "ZZ FHD Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|US| NFL",
            added: added
        )
        let index = ChannelMatchIndex(
            channels: [foreign, usLive, caFrench, caEnglish, usFHD],
            programmes: [:],
            now: added
        )
        let feeds = index.feeds(
            for: game,
            among: [game],
            preferredCountries: SmartSelectionConfig.default.countries
        )
        XCTAssertEqual(feeds.count, 5)
        XCTAssertTrue(feeds.allSatisfy { $0.tier == .confirmed })
        XCTAssertEqual(feeds.map(\.channel.id), [
            usFHD.channel.id,
            usLive.channel.id,
            caEnglish.channel.id,
            caFrench.channel.id,
            foreign.channel.id
        ])
    }

    func testIndexHandlesFullCatalog() {
        let base = Date(timeIntervalSince1970: 1_798_394_400)
        let now = base.addingTimeInterval(-3600)
        let added = Int(now.timeIntervalSince1970)
        let networks = ["CBS", "FOX", "NBC", "ESPN"]
        var events: [SportsEvent] = []
        events.reserveCapacity(300)
        var channels: [MatchChannel] = []
        channels.reserveCapacity(40_000)

        for index in 0..<300 {
            let away = SportsTeam(name: "Alpha\(index)", shortName: "Alpha\(index)", abbreviation: "A\(index)")
            let home = SportsTeam(name: "Beta\(index)", shortName: "Beta\(index)", abbreviation: "B\(index)")
            events.append(SportsEvent(
                id: "perf-\(index)",
                title: "Alpha\(index) at Beta\(index)",
                sport: .nfl,
                league: "NFL",
                start: base,
                status: "Scheduled",
                state: "pre",
                teams: [away, home],
                broadcasts: [networks[index % networks.count]],
                score: nil
            ))
            channels.append(MatchChannel(
                channel: LiveChannel(
                    streamID: index + 1,
                    name: "NFL Game Pass \(index + 1) : Alpha\(index) @ Beta\(index) 1:00 PM",
                    categoryID: "1",
                    addedTimestamp: added
                ),
                categoryName: "|US| NFL",
                guideTitle: nil
            ))
        }
        for index in 0..<39_700 {
            let name: String
            switch index % 4 {
            case 0: name = "US Channel \(index) HD"
            case 1: name = "|US| Sports \(index) FHD"
            case 2: name = "News \(index)"
            default: name = "Sports Network \(index) 4K"
            }
            channels.append(MatchChannel(
                channel: LiveChannel(
                    streamID: 100_000 + index,
                    name: name,
                    categoryID: "1",
                    addedTimestamp: added
                ),
                categoryName: "|US| Sports",
                guideTitle: nil
            ))
        }

        let started = Date()
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: base)
        var total = 0
        for game in events {
            total += index.feeds(for: game, among: events, preferredCountries: ["US"]).count
        }
        let elapsed = Date().timeIntervalSince(started)
        print("Full catalog index and 300 event lookups took \(elapsed) seconds")
        XCTAssertLessThan(elapsed, 5.0)
        XCTAssertGreaterThanOrEqual(total, 300)
    }
}
