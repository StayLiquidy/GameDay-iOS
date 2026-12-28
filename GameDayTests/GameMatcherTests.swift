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

    func testSundaySlateFirstFeedIsConfirmedUSEnglishAndGamePassConfirmed() {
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
            let matchChannel = SundaySlateFixture.matchChannels.first { $0.channel.id == first.channel.id }
            let categoryName = matchChannel?.categoryName ?? ""
            let combined = "\(first.channel.name) \(categoryName)"
            let isUS = categoryName.hasPrefix("|US|")
                || first.channel.name.hasPrefix("|US|")
                || first.channel.name.hasPrefix("US ")
            XCTAssertTrue(isUS, "\(event.title) first feed is not US: \(first.channel.name) [\(categoryName)]")
            let lower = combined.lowercased()
            let nonEnglish = ["arabic", "francais", "espanol", "deutsch", "castellano"]
            XCTAssertFalse(nonEnglish.contains { lower.contains($0) }, "\(event.title) first feed is not English: \(first.channel.name)")
            let text = " \(SportsText.normalize(first.channel.name)) "
            for team in event.teams {
                let full = SportsText.normalize(team.name)
                let short = SportsText.normalize(team.shortName)
                let namesTeam = (!full.isEmpty && text.contains(" \(full) "))
                    || (!short.isEmpty && text.contains(" \(short) "))
                XCTAssertTrue(namesTeam, "\(event.title) first feed \(first.channel.name) does not name \(team.name)")
            }
            let expected = expectedPrefixes[event.id] ?? ""
            let gamePass = feeds.first { $0.channel.name.hasPrefix(expected) }
            XCTAssertNotNil(gamePass, "\(event.title) missing \(expected)")
            XCTAssertEqual(gamePass?.tier, .confirmed, "\(event.title) Game Pass feed is not confirmed")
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

    func testRemainderAliasDoesNotConfirmWrongGame() {
        let newcastle = team("Newcastle United", "Newcastle", "NEW")
        let city = team("Manchester City", "Manchester City", "MCI")
        let game = event(
            id: "newcastle-city",
            title: "Newcastle United at Manchester City",
            sport: .soccer,
            league: "Premier League",
            teams: [newcastle, city],
            broadcasts: [""]
        )
        let channel = matchChannel(
            id: 91_001,
            name: "EPL 05: Leeds United vs Manchester City",
            category: "|UK| Soccer"
        )
        let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: SundaySlateFixture.now)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US", "UK"])
        XCTAssertFalse(feeds.contains { $0.channel.id == channel.channel.id && $0.tier == .confirmed })
    }

    func testQualifierBeforeTeamNameDoesNotConfirmWrongGame() {
        let texas = team("Texas Longhorns", "Texas", "TEX")
        let baylor = team("Baylor Bears", "Baylor", "BAY")
        let texasGame = event(
            id: "texas-baylor",
            title: "Texas Longhorns vs Baylor Bears",
            sport: .ncaaf,
            league: "College Football",
            teams: [texas, baylor],
            broadcasts: ["ESPN"]
        )
        let northTexas = matchChannel(
            id: 91_011,
            name: "NCAAF 06: North Texas vs Baylor",
            category: "College Football"
        )
        let texasIndex = ChannelMatchIndex(channels: [northTexas], programmes: [:], now: SundaySlateFixture.now)
        let texasFeeds = texasIndex.feeds(for: texasGame, among: [texasGame], preferredCountries: ["US"])
        XCTAssertFalse(texasFeeds.contains { $0.channel.id == northTexas.channel.id && $0.tier == .confirmed })

        let michigan = team("Michigan Wolverines", "Michigan", "MICH")
        let ohioState = team("Ohio State Buckeyes", "Ohio State", "OSU")
        let michiganGame = event(
            id: "michigan-ohio",
            title: "Michigan Wolverines vs Ohio State Buckeyes",
            sport: .ncaaf,
            league: "College Football",
            teams: [michigan, ohioState],
            broadcasts: ["FOX"]
        )
        let westernMichigan = matchChannel(
            id: 91_012,
            name: "NCAAF 07: Western Michigan vs Ohio State",
            category: "College Football"
        )
        let michiganIndex = ChannelMatchIndex(channels: [westernMichigan], programmes: [:], now: SundaySlateFixture.now)
        let michiganFeeds = michiganIndex.feeds(for: michiganGame, among: [michiganGame], preferredCountries: ["US"])
        XCTAssertFalse(michiganFeeds.contains { $0.channel.id == westernMichigan.channel.id && $0.tier == .confirmed })
    }

    func testQualifierTeamNamesStillMatchOwnLabels() {
        let added = utc(2026, 12, 27, 18, 30)
        let westVirginia = team("West Virginia Mountaineers", "West Virginia", "WVU")
        let pittsburgh = team("Pittsburgh Panthers", "Pittsburgh", "PITT")
        let wvGame = event(
            id: "wv-pitt",
            title: "West Virginia vs Pittsburgh",
            sport: .ncaaf,
            league: "College Football",
            start: added,
            teams: [westVirginia, pittsburgh],
            broadcasts: ["ESPN"]
        )
        let wvChannel = matchChannel(
            id: 91_013,
            name: "West Virginia vs Pittsburgh @ Dec 27 1:00 PM",
            category: "College Football",
            added: added
        )
        let wvIndex = ChannelMatchIndex(channels: [wvChannel], programmes: [:], now: added)
        let wvFeeds = wvIndex.feeds(for: wvGame, among: [wvGame], preferredCountries: ["US"])
        XCTAssertEqual(wvFeeds.first { $0.channel.id == wvChannel.channel.id }?.tier, .confirmed)

        let northCarolina = team("North Carolina Tar Heels", "North Carolina", "UNC")
        let duke = team("Duke Blue Devils", "Duke", "DUKE")
        let ncGame = event(
            id: "unc-duke",
            title: "North Carolina vs Duke",
            sport: .ncaaf,
            league: "College Football",
            start: added,
            teams: [northCarolina, duke],
            broadcasts: ["ESPN"]
        )
        let ncChannel = matchChannel(
            id: 91_014,
            name: "North Carolina vs Duke @ Dec 27 1:00 PM",
            category: "College Football",
            added: added
        )
        let ncIndex = ChannelMatchIndex(channels: [ncChannel], programmes: [:], now: added)
        let ncFeeds = ncIndex.feeds(for: ncGame, among: [ncGame], preferredCountries: ["US"])
        XCTAssertEqual(ncFeeds.first { $0.channel.id == ncChannel.channel.id }?.tier, .confirmed)

        let newEngland = team("New England Patriots", "Patriots", "NE")
        let miami = team("Miami Dolphins", "Dolphins", "MIA")
        let neGame = event(
            id: "ne-mia",
            title: "New England Patriots vs Miami Dolphins",
            start: added,
            teams: [newEngland, miami],
            broadcasts: ["CBS"]
        )
        let neChannel = matchChannel(
            id: 91_015,
            name: "New England Patriots vs Miami Dolphins @ Dec 27 1:00 PM",
            category: "NFL",
            added: added
        )
        let neIndex = ChannelMatchIndex(channels: [neChannel], programmes: [:], now: added)
        let neFeeds = neIndex.feeds(for: neGame, among: [neGame], preferredCountries: ["US"])
        XCTAssertEqual(neFeeds.first { $0.channel.id == neChannel.channel.id }?.tier, .confirmed)
    }

    func testFullNamesIgnoreFollowerWords() {
        let buccaneers = team("Tampa Bay Buccaneers", "Buccaneers", "TB")
        let falcons = team("Atlanta Falcons", "Falcons", "ATL")
        let game = event(
            id: "tb-atl",
            title: "Tampa Bay Buccaneers at Atlanta Falcons",
            teams: [buccaneers, falcons],
            broadcasts: ["CBS"]
        )
        let fullNameChannel = matchChannel(
            id: 91_021,
            name: "Tampa Bay Buccaneers @ Atlanta Falcons Peacock",
            category: "NFL"
        )
        let shortSuffixChannel = matchChannel(
            id: 91_022,
            name: "NFL 03: Buccaneers SD vs Falcons Backup",
            category: "NFL"
        )
        let index = ChannelMatchIndex(
            channels: [fullNameChannel, shortSuffixChannel],
            programmes: [:],
            now: SundaySlateFixture.now
        )
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first { $0.channel.id == fullNameChannel.channel.id }?.tier, .confirmed)
        XCTAssertEqual(feeds.first { $0.channel.id == shortSuffixChannel.channel.id }?.tier, .confirmed)
    }

    func testLeadingPartAliasAcceptsWidenedFollowers() {
        let texas = team("Texas Longhorns", "Texas", "TEX")
        let baylor = team("Baylor Bears", "Baylor", "BAY")
        let game = event(
            id: "texas-baylor",
            title: "Texas Longhorns vs Baylor Bears",
            sport: .ncaaf,
            league: "College Football",
            teams: [texas, baylor],
            broadcasts: ["ESPN"]
        )
        let followers = [
            "sd", "hevc", "raw", "backup", "feed", "home", "away", "week",
            "january", "february", "march", "april", "june", "july", "august",
            "september", "october", "november", "december",
            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
            "tnt", "tbs", "trutv", "cbssn", "btn", "sec", "acc", "peacock", "prime",
            "dazn", "max", "disney"
        ]
        let channels = followers.enumerated().map { offset, word in
            matchChannel(
                id: 91_030 + offset,
                name: "Texas \(word) vs Baylor",
                category: "College Football"
            )
        }
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: SundaySlateFixture.now)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        let confirmedIDs = Set(feeds.filter { $0.tier == .confirmed }.map(\.channel.id))
        for channel in channels {
            XCTAssertTrue(confirmedIDs.contains(channel.channel.id), channel.channel.name)
        }
    }

    func testNetworkEvidenceRejectsSiblingsCategoryOnlyCountryAndEventLabels() {
        let giants = team("New York Giants", "Giants", "NYG")
        let lions = team("Detroit Lions", "Lions", "DET")
        let game = event(
            id: "giants-lions",
            title: "New York Giants at Detroit Lions",
            teams: [giants, lions],
            broadcasts: ["ABC", "ESPN"]
        )
        let added = SundaySlateFixture.now
        let badNames: [(Int, String, String)] = [
            (91_101, "ABC News Live", "US News"),
            (91_102, "ESPN News", "US Sports"),
            (91_103, "ESPN Deportes", "US Sports"),
            (91_104, "ESPN 2", "US Sports"),
            (91_105, "ESPN 8 Ocho", "US Sports"),
            (91_106, "US Sports HD", "ESPN"),
            (91_107, "ESPN NL 11| Cavaliers vs Lakers (2026-12-28 07:00:00)", "Sports"),
            (91_108, "|FR| ESPN", "|FR| Sports")
        ]
        var channels = badNames.map { id, name, category in
            matchChannel(id: id, name: name, category: category, added: added)
        }
        let validESPN = matchChannel(id: 91_109, name: "ESPN", category: "US Sports", added: added)
        let validABC = matchChannel(id: 91_110, name: "ABC", category: "US Sports", added: added)
        channels.append(contentsOf: [validESPN, validABC])
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        let likelyIDs = Set(feeds.filter { $0.tier == .likely }.map(\.channel.id))
        for (id, name, _) in badNames {
            XCTAssertFalse(likelyIDs.contains(id), "Should not be likely: \(name)")
        }
        XCTAssertTrue(likelyIDs.contains(validESPN.channel.id))
        XCTAssertTrue(likelyIDs.contains(validABC.channel.id))
    }

    func testNetworkEvidenceHandlesSiblingsFS1AndStationNumbers() {
        let giants = team("New York Giants", "Giants", "NYG")
        let lions = team("Detroit Lions", "Lions", "DET")
        let added = SundaySlateFixture.now

        func likelyNames(for networks: [String], channelNames: [String]) -> Set<String> {
            let game = event(
                id: "network-test-\(networks.joined(separator: "-"))",
                title: "New York Giants at Detroit Lions",
                teams: [giants, lions],
                broadcasts: networks
            )
            let channels = channelNames.enumerated().map { offset, name in
                matchChannel(id: 91_300 + offset, name: name, category: "|US| Sports", added: added)
            }
            let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
            let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
            return Set(feeds.filter { $0.tier == .likely }.map(\.channel.name))
        }

        let fs1 = likelyNames(for: ["FS1"], channelNames: ["FOX SPORTS 1", "FS1", "FOX SPORTS 2", "FOX"])
        XCTAssertTrue(fs1.contains("FOX SPORTS 1"))
        XCTAssertTrue(fs1.contains("FS1"))
        XCTAssertFalse(fs1.contains("FOX SPORTS 2"))
        XCTAssertFalse(fs1.contains("FOX"))

        let fox = likelyNames(
            for: ["FOX"],
            channelNames: ["FOX", "FOX SPORTS 1", "FOX News", "FOX Business", "FOX 5", "FOX Sports 1"]
        )
        XCTAssertTrue(fox.contains("FOX"))
        XCTAssertTrue(fox.contains("FOX 5"))
        XCTAssertFalse(fox.contains("FOX SPORTS 1"))
        XCTAssertFalse(fox.contains("FOX News"))
        XCTAssertFalse(fox.contains("FOX Business"))
        XCTAssertFalse(fox.contains("FOX Sports 1"))

        let cw = likelyNames(for: ["CW"], channelNames: ["CW", "CW 11", "CW News"])
        XCTAssertTrue(cw.contains("CW"))
        XCTAssertTrue(cw.contains("CW 11"))
        XCTAssertFalse(cw.contains("CW News"))

        let espn = likelyNames(
            for: ["ESPN"],
            channelNames: ["ESPN", "ESPN 1", "ESPN 2", "ESPN 8 Ocho", "ESPN2", "ESPN News"]
        )
        XCTAssertTrue(espn.contains("ESPN"))
        XCTAssertTrue(espn.contains("ESPN 1"))
        XCTAssertFalse(espn.contains("ESPN 2"))
        XCTAssertFalse(espn.contains("ESPN 8 Ocho"))
        XCTAssertFalse(espn.contains("ESPN2"))
        XCTAssertFalse(espn.contains("ESPN News"))

        let abc = likelyNames(
            for: ["ABC"],
            channelNames: ["|US| ABC 7 [FORT MYERS]", "ABC News Live", "ABC"]
        )
        XCTAssertTrue(abc.contains("|US| ABC 7 [FORT MYERS]"))
        XCTAssertFalse(abc.contains("ABC News Live"))
        XCTAssertTrue(abc.contains("ABC"))
    }

    func testNetworkEvidenceRanksNationalBeforeLocalAffiliatesAndCapsThem() {
        let giants = team("New York Giants", "Giants", "NYG")
        let lions = team("Detroit Lions", "Lions", "DET")
        let added = SundaySlateFixture.now
        let game = event(
            id: "giants-lions-local",
            title: "New York Giants at Detroit Lions",
            teams: [giants, lions],
            broadcasts: ["ABC"]
        )
        var channels = [matchChannel(id: 91_201, name: "ABC", category: "|US| Sports", added: added)]
        for index in 0..<12 {
            channels.append(matchChannel(
                id: 91_210 + index,
                name: "|US| ABC \(index + 1) [City \(index)]",
                category: "|US| Sports",
                added: added
            ))
        }
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        let likely = feeds.filter { $0.tier == .likely }
        XCTAssertEqual(likely.first?.channel.name, "ABC")
        XCTAssertEqual(likely.count, 11)
        XCTAssertEqual(likely.filter { $0.channel.name.contains("[") }.count, 10)
        XCTAssertEqual(likely.first?.reason, "National channel carries ABC")
    }

    func testLocalStationNamingTeamIsNotCapped() {
        let jets = team("New York Jets", "Jets", "NYJ")
        let patriots = team("New England Patriots", "Patriots", "NE")
        let added = SundaySlateFixture.now
        let game = event(
            id: "jets-patriots",
            title: "New York Jets at New England Patriots",
            teams: [jets, patriots],
            broadcasts: ["CBS"]
        )
        let words = ["AAA", "AAB", "AAC", "AAD", "AAE", "AAF", "AAG", "AAH", "AAI", "AAJ", "AAK", "AAL"]
        let channels = words.enumerated().map { index, word in
            matchChannel(
                id: 91_400 + index,
                name: "|US| NFL TEAMS: CBS Jets (W\(word)) New York",
                category: "|US| NFL TEAMS",
                added: added
            )
        }
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        let likelyIDs = Set(feeds.filter { $0.tier == .likely }.map(\.channel.id))
        for channel in channels {
            XCTAssertTrue(likelyIDs.contains(channel.channel.id), channel.channel.name)
        }
    }

    func testBareFootballDoesNotRejectNCAAF() {
        let army = team("Army Black Knights", "Army", "ARMY")
        let virginiaTech = team("Virginia Tech Hokies", "Virginia Tech", "VT")
        let added = utc(2026, 12, 27, 18, 30)
        let start = utc(2026, 12, 29, 1, 0)
        let game = event(
            id: "army-vt",
            title: "Army vs Virginia Tech",
            sport: .ncaaf,
            league: "College Football",
            start: start,
            teams: [army, virginiaTech],
            broadcasts: ["Disney+"]
        )
        let footballChannel = matchChannel(
            id: 91_031,
            name: "Football: Football: Army vs Virginia Tech @ Dec 28 8:00 PM :Disney+ SE  01",
            category: "|SE| Sports",
            added: added
        )
        let soccerChannel = matchChannel(
            id: 91_032,
            name: "Soccer: Army vs Virginia Tech @ Dec 28 8:00 PM :Disney+ SE  02",
            category: "|SE| Sports",
            added: added
        )
        let index = ChannelMatchIndex(channels: [footballChannel, soccerChannel], programmes: [:], now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first { $0.channel.id == footballChannel.channel.id }?.tier, .confirmed)
        XCTAssertNotEqual(feeds.first { $0.channel.id == soccerChannel.channel.id }?.tier, .confirmed)
    }

    func testQualityRankRecognizesResolutionTokens() {
        let added = utc(2026, 12, 27, 18, 30)
        let start = utc(2026, 12, 27, 18, 0)
        let panthers = team("Carolina Panthers", "Panthers", "CAR")
        let steelers = team("Pittsburgh Steelers", "Steelers", "PIT")
        let game = event(
            id: "quality-car-pit",
            title: "Carolina Panthers at Pittsburgh Steelers",
            start: start,
            teams: [panthers, steelers],
            broadcasts: ["FOX"]
        )
        let live = matchChannel(
            id: 91_041,
            name: "A Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|US| NFL",
            added: added
        )
        let hd = matchChannel(
            id: 91_042,
            name: "B 720p Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|US| NFL",
            added: added
        )
        let fhd = matchChannel(
            id: 91_043,
            name: "C 1080p Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00",
            category: "|US| NFL",
            added: added
        )
        let index = ChannelMatchIndex(channels: [live, hd, fhd], programmes: [:], now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        XCTAssertEqual(feeds.map(\.channel.id), [fhd.channel.id, hd.channel.id, live.channel.id])
        XCTAssertEqual(feeds.first?.advertisedQuality, "FHD")
        XCTAssertEqual(feeds.dropFirst().first?.advertisedQuality, "HD")
    }

    func testSundaySlateIncludesAll269RealLabels() {
        XCTAssertEqual(SundaySlateFixture.labels.count, 269)
    }

    func testListedNetworkRanksFirstAmongGuideConfirmedFeeds() {
        let giants = team("New York Giants", "Giants", "NYG")
        let lions = team("Detroit Lions", "Lions", "DET")
        let start = SundaySlateFixture.now
        let added = start
        let game = event(
            id: "giants-lions-networks",
            title: "New York Giants at Detroit Lions",
            start: start,
            teams: [giants, lions],
            broadcasts: ["ABC", "ESPN"]
        )
        let espn2 = matchChannel(id: 92_001, name: "|US| ESPN 2 ᴴᴰ", category: "|US| Sports", added: added)
        let espn = matchChannel(id: 92_002, name: "|US| ESPN ᴴᴰ", category: "|US| Sports", added: added)
        let abc = matchChannel(id: 92_003, name: "|US| ABC (WABC)", category: "|US| Sports", added: added)
        let programme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "New York Giants vs Detroit Lions",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let programmes = [
            espn2.channel.id: [programme],
            espn.channel.id: [programme],
            abc.channel.id: [programme]
        ]
        let index = ChannelMatchIndex(channels: [espn2, espn, abc], programmes: programmes, now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        XCTAssertEqual(feeds.map(\.channel.id), [espn.channel.id, abc.channel.id, espn2.channel.id])
    }

    func testNoListedNetworksLeavesGuideConfirmedOrderUnchanged() {
        let giants = team("New York Giants", "Giants", "NYG")
        let lions = team("Detroit Lions", "Lions", "DET")
        let start = SundaySlateFixture.now
        let added = start
        let game = event(
            id: "giants-lions-no-networks",
            title: "New York Giants at Detroit Lions",
            start: start,
            teams: [giants, lions],
            broadcasts: []
        )
        let espn2 = matchChannel(id: 92_011, name: "|US| ESPN 2 ᴴᴰ", category: "|US| Sports", added: added)
        let espn = matchChannel(id: 92_012, name: "|US| ESPN ᴴᴰ", category: "|US| Sports", added: added)
        let abc = matchChannel(id: 92_013, name: "|US| ABC (WABC)", category: "|US| Sports", added: added)
        let programme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "New York Giants vs Detroit Lions",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let programmes = [
            espn2.channel.id: [programme],
            espn.channel.id: [programme],
            abc.channel.id: [programme]
        ]
        let index = ChannelMatchIndex(channels: [espn2, espn, abc], programmes: programmes, now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        XCTAssertEqual(feeds.map(\.channel.id), [espn2.channel.id, espn.channel.id, abc.channel.id])
    }

    func testEspnSiblingsDoNotCountAsESPN() {
        let army = team("Army Black Knights", "Army", "ARMY")
        let virginiaTech = team("Virginia Tech Hokies", "Virginia Tech", "VT")
        let added = SundaySlateFixture.now
        let game = event(
            id: "espn-siblings",
            title: "Army vs Virginia Tech",
            sport: .ncaaf,
            league: "College Football",
            start: added,
            teams: [army, virginiaTech],
            broadcasts: ["ESPN"]
        )
        let badNames = [
            "US| ESPN U HD (S)",
            "US| ESPN COLLEGE EXTRA 1",
            "US| ESPN ACC NETWORK HD (S)",
            "US| ESPN SEC NETWORK HD (S)",
            "|US| SEC ESPN ᴴᴰ"
        ]
        let goodNames = [
            "US| ESPN 1 HD (S)",
            "US| ESPN 1 HD ALT (S)",
            "|US| ESPN USA",
            "|US| ESPN ᴴᴰ",
            "US| ESPN 4K (EVENT ONLY) [SLING]"
        ]
        let channels = (badNames + goodNames).enumerated().map { offset, name in
            matchChannel(id: 92_100 + offset, name: name, category: "|US| Sports", added: added)
        }
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
        let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
        let likelyNames = Set(feeds.filter { $0.tier == .likely }.map(\.channel.name))
        for bad in badNames {
            XCTAssertFalse(likelyNames.contains(bad), "Should not be ESPN: \(bad)")
        }
        for good in goodNames {
            XCTAssertTrue(likelyNames.contains(good), "Should be ESPN: \(good)")
        }
        XCTAssertEqual(
            feeds.first { $0.channel.name == "US| ESPN 4K (EVENT ONLY) [SLING]" }?.reason,
            "National channel carries ESPN"
        )
    }

    func testNetworkGamesFindOwnNetworkChannels() {
        let army = team("Army Black Knights", "Army", "ARMY")
        let virginiaTech = team("Virginia Tech Hokies", "Virginia Tech", "VT")
        let added = SundaySlateFixture.now

        func likelyNames(for broadcast: String, channelNames: [String]) -> Set<String> {
            let game = event(
                id: "own-\(broadcast)",
                title: "Army vs Virginia Tech",
                sport: .ncaaf,
                league: "College Football",
                start: added,
                teams: [army, virginiaTech],
                broadcasts: [broadcast]
            )
            let channels = channelNames.enumerated().map { offset, name in
                matchChannel(id: 92_200 + offset, name: name, category: "|US| Sports", added: added)
            }
            let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
            let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
            return Set(feeds.filter { $0.tier == .likely }.map(\.channel.name))
        }

        XCTAssertTrue(likelyNames(for: "SEC Network", channelNames: ["US| ESPN SEC NETWORK HD (S)"])
            .contains("US| ESPN SEC NETWORK HD (S)"))
        XCTAssertTrue(likelyNames(for: "ACC Network", channelNames: ["US| ESPN ACC NETWORK HD (S)"])
            .contains("US| ESPN ACC NETWORK HD (S)"))
        let espnu = likelyNames(for: "ESPNU", channelNames: ["US| ESPN U HD (S)", "US| ESPNU HD"])
        XCTAssertTrue(espnu.contains("US| ESPN U HD (S)"))
        XCTAssertTrue(espnu.contains("US| ESPNU HD"))
    }

    // MARK: - Women's events and college basketball

    func testWomensLabelsNeverMatchMensEvents() {
        let added = utc(2026, 12, 27, 18, 0)
        let start = utc(2026, 12, 28, 23, 0)
        let syracuse = team("Syracuse Orange", "Syracuse", "SYR")
        let duke = team("Duke Blue Devils", "Duke", "DUKE")
        let mensGame = event(
            id: "cuse-duke",
            title: "Syracuse Orange at Duke Blue Devils",
            sport: .ncaab,
            league: "College Basketball",
            start: start,
            teams: [syracuse, duke],
            broadcasts: []
        )

        let womensBasketball = matchChannel(
            id: 93_001,
            name: "D+ DK 03|  NCAA Women's Basketball - Syracuse vs. #15 Duke (2026-12-28 23:00:00)",
            category: "|US| Sports",
            added: added
        )
        let index = ChannelMatchIndex(channels: [womensBasketball], programmes: [:], now: added)
        XCTAssertTrue(index.feeds(for: mensGame, among: [mensGame], preferredCountries: ["US"]).isEmpty)

        let norfolk = team("Norfolk State Spartans", "Norfolk State", "NORF")
        let highPoint = team("High Point Panthers", "High Point", "HPU")
        let norfolkStart = utc(2026, 12, 23, 12, 0)
        let norfolkGame = event(
            id: "norfolk-high-point",
            title: "Norfolk State Spartans at High Point Panthers",
            sport: .ncaab,
            league: "College Basketball",
            start: norfolkStart,
            teams: [norfolk, highPoint],
            broadcasts: []
        )
        let ncaawLabel = matchChannel(
            id: 93_002,
            name: "NCAAW: Norfolk State vs High Point @ Dec 23 12:00 PM :NCAAB W  03",
            category: "|US| Sports",
            added: utc(2026, 12, 22, 12, 0)
        )
        let slotOnlyWLabel = matchChannel(
            id: 93_003,
            name: "Norfolk State vs High Point @ Dec 23 12:00 PM :NCAAB W 03",
            category: "|US| Sports",
            added: utc(2026, 12, 22, 12, 0)
        )
        let ncaawIndex = ChannelMatchIndex(channels: [ncaawLabel, slotOnlyWLabel], programmes: [:], now: utc(2026, 12, 22, 12, 0))
        XCTAssertTrue(ncaawIndex.feeds(for: norfolkGame, among: [norfolkGame], preferredCountries: ["US"]).isEmpty)

        let wnbaLabel = matchChannel(
            id: 93_004,
            name: "WNBA 03 :",
            category: "|US| Sports",
            added: added
        )
        let wnbaIndex = ChannelMatchIndex(channels: [wnbaLabel], programmes: [:], now: added)
        XCTAssertTrue(wnbaIndex.feeds(for: mensGame, among: [mensGame], preferredCountries: ["US"]).isEmpty)

        let wParenLabel = matchChannel(
            id: 93_005,
            name: "NCAAB: Syracuse vs. #15 Duke @ Dec 28 7:00 PM (W)",
            category: "|US| Sports",
            added: added
        )
        let nbaTeams = [
            team("New York Knicks", "Knicks", "NY"),
            team("Boston Celtics", "Celtics", "BOS")
        ]
        let nbaGame = event(
            id: "knicks-celtics",
            title: "New York Knicks at Boston Celtics",
            sport: .nba,
            league: "NBA",
            start: utc(2026, 12, 28, 19, 0),
            teams: nbaTeams,
            broadcasts: []
        )
        let nflTeams = [
            team("New York Giants", "Giants", "NYG"),
            team("Detroit Lions", "Lions", "DET")
        ]
        let nflGame = event(
            id: "giants-lions-w",
            title: "New York Giants at Detroit Lions",
            sport: .nfl,
            league: "NFL",
            start: utc(2026, 12, 28, 19, 0),
            teams: nflTeams,
            broadcasts: []
        )
        let wParenChannel = matchChannel(
            id: 93_006,
            name: "NFL: Giants vs. Lions @ Dec 28 7:00 PM (W)",
            category: "|US| Sports",
            added: added
        )
        let wParenIndex = ChannelMatchIndex(channels: [wParenLabel, wParenChannel], programmes: [:], now: added)
        XCTAssertTrue(wParenIndex.feeds(for: mensGame, among: [mensGame], preferredCountries: ["US"]).isEmpty)
        XCTAssertTrue(wParenIndex.feeds(for: nbaGame, among: [nbaGame], preferredCountries: ["US"]).isEmpty)
        XCTAssertTrue(wParenIndex.feeds(for: nflGame, among: [nflGame], preferredCountries: ["US"]).isEmpty)

        let guideChannel = matchChannel(id: 93_007, name: "US Sports 1", category: "|US| Sports", added: added)
        let womensProgramme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "NCAA Women's Basketball: Syracuse vs Duke",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let wParenGuideChannel = matchChannel(id: 93_008, name: "US Sports 2", category: "|US| Sports", added: added)
        let wParenProgramme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "Duke Blue Devils (W)",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let guideIndex = ChannelMatchIndex(
            channels: [guideChannel, wParenGuideChannel],
            programmes: [
                guideChannel.channel.id: [womensProgramme],
                wParenGuideChannel.channel.id: [wParenProgramme]
            ],
            now: added
        )
        XCTAssertTrue(guideIndex.feeds(for: mensGame, among: [mensGame], preferredCountries: ["US"]).isEmpty)
    }

    func testOrdinaryChannelWithParenWIsUnaffected() {
        let added = utc(2026, 12, 27, 18, 0)
        let start = utc(2026, 12, 28, 23, 0)
        let syracuse = team("Syracuse Orange", "Syracuse", "SYR")
        let duke = team("Duke Blue Devils", "Duke", "DUKE")
        let mensGame = event(
            id: "cuse-duke-ordinary",
            title: "Syracuse Orange at Duke Blue Devils",
            sport: .ncaab,
            league: "College Basketball",
            start: start,
            teams: [syracuse, duke],
            broadcasts: []
        )
        let channel = matchChannel(
            id: 93_010,
            name: "CA: CRAVE 3 FHD (W)",
            category: "|CA| Sports",
            added: added
        )
        let programme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "Syracuse Orange vs Duke Blue Devils",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let index = ChannelMatchIndex(
            channels: [channel],
            programmes: [channel.channel.id: [programme]],
            now: added
        )
        let feeds = index.feeds(for: mensGame, among: [mensGame], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first { $0.channel.id == channel.channel.id }?.tier, .confirmed)
    }

    func testRealMensCollegeBasketballLabelsMatch() {
        let added = utc(2026, 12, 28, 12, 0)
        let cincinnati = team("Cincinnati Bearcats", "Cincinnati", "CIN")
        let kansas = team("Kansas Jayhawks", "Kansas", "KU")
        let cincinnatiGame = event(
            id: "cincinnati-kansas",
            title: "Cincinnati Bearcats at Kansas Jayhawks",
            sport: .ncaab,
            league: "College Basketball",
            start: utc(2026, 12, 28, 18, 0),
            teams: [cincinnati, kansas],
            broadcasts: []
        )
        let label = matchChannel(
            id: 93_020,
            name: "NCAAB 1 Cincinnati at Kansas 1PM",
            category: "|US| Sports",
            added: added
        )
        let index = ChannelMatchIndex(channels: [label], programmes: [:], now: added)
        let feeds = index.feeds(for: cincinnatiGame, among: [cincinnatiGame], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first { $0.channel.id == label.channel.id }?.tier, .confirmed)

        let syracuse = team("Syracuse Orange", "Syracuse", "SYR")
        let floridaState = team("Florida State Seminoles", "Florida State", "FSU")
        let syracuseStart = utc(2026, 12, 29, 23, 0)
        let syracuseGame = event(
            id: "syracuse-florida-state",
            title: "Syracuse Orange at Florida State Seminoles",
            sport: .ncaab,
            league: "College Basketball",
            start: syracuseStart,
            teams: [syracuse, floridaState],
            broadcasts: []
        )
        let mensLabel = matchChannel(
            id: 93_021,
            name: "D+ DK 11|  NCAA Men's Basketball - Syracuse vs. Florida State (2026-12-29 23:00:00)",
            category: "|US| Sports",
            added: added
        )
        let mensIndex = ChannelMatchIndex(channels: [mensLabel], programmes: [:], now: added)
        let mensFeeds = mensIndex.feeds(for: syracuseGame, among: [syracuseGame], preferredCountries: ["US"])
        XCTAssertEqual(mensFeeds.first { $0.channel.id == mensLabel.channel.id }?.tier, .confirmed)
    }

    func testBareBasketballIsAmbiguousButExplicitNBARejectsNCAAB() {
        let added = utc(2026, 12, 28, 12, 0)
        let start = utc(2026, 12, 28, 18, 0)
        let cincinnati = team("Cincinnati Bearcats", "Cincinnati", "CIN")
        let kansas = team("Kansas Jayhawks", "Kansas", "KU")
        let ncaabGame = event(
            id: "bare-basketball-ncaab",
            title: "Cincinnati Bearcats at Kansas Jayhawks",
            sport: .ncaab,
            league: "College Basketball",
            start: start,
            teams: [cincinnati, kansas],
            broadcasts: []
        )
        let nbaGame = event(
            id: "bare-basketball-nba",
            title: "Cincinnati Bearcats at Kansas Jayhawks",
            sport: .nba,
            league: "NBA",
            start: start,
            teams: [cincinnati, kansas],
            broadcasts: []
        )
        let bare = matchChannel(
            id: 93_030,
            name: "Basketball: Cincinnati at Kansas @ Dec 28 1:00 PM",
            category: "|US| Sports",
            added: added
        )
        let nbaOnly = matchChannel(
            id: 93_031,
            name: "NBA Basketball: Cincinnati at Kansas @ Dec 28 1:00 PM",
            category: "|US| Sports",
            added: added
        )
        let index = ChannelMatchIndex(channels: [bare, nbaOnly], programmes: [:], now: added)
        let ncaabFeeds = index.feeds(for: ncaabGame, among: [ncaabGame], preferredCountries: ["US"])
        XCTAssertEqual(ncaabFeeds.first { $0.channel.id == bare.channel.id }?.tier, .confirmed)
        XCTAssertNil(ncaabFeeds.first { $0.channel.id == nbaOnly.channel.id })

        let nbaFeeds = index.feeds(for: nbaGame, among: [nbaGame], preferredCountries: ["US"])
        XCTAssertEqual(nbaFeeds.first { $0.channel.id == bare.channel.id }?.tier, .confirmed)
        XCTAssertEqual(nbaFeeds.first { $0.channel.id == nbaOnly.channel.id }?.tier, .confirmed)
    }

    // MARK: - UFC matching

    private func ufcEvent(id: String, title: String, start: Date) -> SportsEvent {
        SportsEvent(
            id: id,
            title: title,
            sport: .ufc,
            league: "UFC",
            start: start,
            status: "Scheduled",
            state: "pre",
            teams: [],
            broadcasts: ["Paramount+"],
            score: nil
        )
    }

    func testUFCLabelMatchesCardNumberOrBothHeadlinersAndDate() {
        let start = utc(2026, 12, 27, 23, 0)
        let added = utc(2026, 12, 27, 12, 0)
        let card = ufcEvent(id: "ufc-336", title: "UFC 336: Van vs. Kape", start: start)
        let byNumber = matchChannel(id: 94_001, name: "UFC 336 HD", category: "|US| Sports", added: added)
        let byHeadliners = matchChannel(id: 94_002, name: "UFC: Van vs. Kape", category: "|US| Sports", added: added)
        let noUFC = matchChannel(id: 94_003, name: "Van vs. Kape", category: "|US| Sports", added: added)
        let otherCard = matchChannel(id: 94_004, name: "UFC 324 | Topuria vs. Gaethje", category: "|US| Sports", added: added)
        let wrongDate = matchChannel(id: 94_005, name: "UFC 336: Van vs. Kape @ Dec 20 10:00 PM", category: "|US| Sports", added: added)
        let stale = matchChannel(id: 94_006, name: "UFC 336 HD", category: "|US| Sports", added: utc(2026, 12, 6, 12, 0))
        let channels = [byNumber, byHeadliners, noUFC, otherCard, wrongDate, stale]
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
        let feeds = index.feeds(for: card, among: [card], preferredCountries: ["US"])
        let confirmed = Set(feeds.filter { $0.tier == .confirmed }.map(\.channel.id))
        XCTAssertEqual(confirmed, [byNumber.channel.id, byHeadliners.channel.id])
        XCTAssertTrue(feeds.allSatisfy { $0.channel.id == byNumber.channel.id || $0.channel.id == byHeadliners.channel.id })

        let card4 = ufcEvent(id: "ufc-4", title: "UFC 4: Alpha vs. Beta", start: start)
        let emptySlot = matchChannel(id: 94_007, name: "UFC 04 :", category: "|US| Sports", added: added)
        let slotIndex = ChannelMatchIndex(channels: [emptySlot], programmes: [:], now: added)
        XCTAssertTrue(slotIndex.feeds(for: card4, among: [card4], preferredCountries: ["US"]).isEmpty)
    }

    func testUFCFightNightHeadlinersAndWordsThatAreNotEvidence() {
        let start = utc(2027, 1, 3, 1, 0)
        let added = utc(2027, 1, 2, 12, 0)
        let night = ufcEvent(id: "ufc-night", title: "UFC Fight Night: Rodriguez vs. Garcia", start: start)
        let full = matchChannel(id: 94_020, name: "UFC Fight Night: Rodriguez vs. Garcia", category: "|US| Sports", added: added)
        let headliners = matchChannel(id: 94_021, name: "UFC: Rodriguez vs. Garcia", category: "|US| Sports", added: added)
        let mainCard = matchChannel(id: 94_022, name: "UFC Fight Night | Main Card", category: "|US| Sports", added: added)
        let oneHeadliner = matchChannel(id: 94_023, name: "UFC Main Card: Rodriguez", category: "|US| Sports", added: added)
        let noUFC = matchChannel(id: 94_024, name: "Fight Night: Rodriguez vs. Garcia", category: "|US| Sports", added: added)
        let numbered = matchChannel(id: 94_025, name: "UFC 336 | Fight Night", category: "|US| Sports", added: added)
        let channels = [full, headliners, mainCard, oneHeadliner, noUFC, numbered]
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: added)
        let feeds = index.feeds(for: night, among: [night], preferredCountries: ["US"])
        XCTAssertEqual(feeds.filter { $0.tier == .confirmed }.map(\.channel.id).sorted(), [full.channel.id, headliners.channel.id].sorted())
        XCTAssertEqual(Set(feeds.map(\.channel.id)), [full.channel.id, headliners.channel.id])
    }

    func testUFCGuideMatchesCardAndOutsideWindowIsIgnored() {
        let start = utc(2026, 12, 27, 23, 0)
        let added = utc(2026, 12, 27, 12, 0)
        let card = ufcEvent(id: "ufc-336-guide", title: "UFC 336: Van vs. Kape", start: start)
        let goodChannel = matchChannel(id: 94_040, name: "US Sports 1", category: "|US| Sports", added: added)
        let outsideChannel = matchChannel(id: 94_041, name: "US Sports 2", category: "|US| Sports", added: added)
        let womensChannel = matchChannel(id: 94_042, name: "US Sports 3", category: "|US| Sports", added: added)
        let goodProgramme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "UFC 336: Van vs. Kape",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let outsideProgramme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(4 * 3600),
            stop: start.addingTimeInterval(6 * 3600),
            title: "UFC 336: Van vs. Kape",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let womensProgramme = GuideProgramme(
            channelID: "guide",
            start: start.addingTimeInterval(-600),
            stop: start.addingTimeInterval(3600),
            title: "UFC 336 Women's Main Card",
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
        let programmes = [
            goodChannel.channel.id: [goodProgramme],
            outsideChannel.channel.id: [outsideProgramme],
            womensChannel.channel.id: [womensProgramme]
        ]
        let index = ChannelMatchIndex(channels: [goodChannel, outsideChannel, womensChannel], programmes: programmes, now: added)
        let feeds = index.feeds(for: card, among: [card], preferredCountries: ["US"])
        XCTAssertEqual(feeds.first { $0.channel.id == goodChannel.channel.id }?.tier, .confirmed)
        XCTAssertNil(feeds.first { $0.channel.id == outsideChannel.channel.id })
        XCTAssertNil(feeds.first { $0.channel.id == womensChannel.channel.id })
    }

    // MARK: - Performance with a full college basketball week

    func testScheduleRebuildFullCatalogWith900EventsAnd100InWindow() {
        let base = Date(timeIntervalSince1970: 1_798_394_400)
        let now = base.addingTimeInterval(-3600)
        let added = Int(now.timeIntervalSince1970)
        let networks = ["CBS", "FOX", "NBC", "ESPN"]
        var events: [SportsEvent] = []
        events.reserveCapacity(900)
        var channels: [MatchChannel] = []
        channels.reserveCapacity(40_000)

        for index in 0..<100 {
            let sport: Sport
            let league: String
            if index < 20 {
                sport = .nfl
                league = "NFL"
            } else if index < 40 {
                sport = .nba
                league = "NBA"
            } else {
                sport = .ncaab
                league = "College Basketball"
            }
            let away = SportsTeam(name: "Away\(index)", shortName: "Away\(index)", abbreviation: "A\(index)")
            let home = SportsTeam(name: "Home\(index)", shortName: "Home\(index)", abbreviation: "H\(index)")
            events.append(SportsEvent(
                id: "window-\(index)",
                title: "Away\(index) at Home\(index)",
                sport: sport,
                league: league,
                start: base.addingTimeInterval(Double(index % 5) * 1800),
                status: "Scheduled",
                state: "pre",
                teams: [away, home],
                broadcasts: [networks[index % networks.count]],
                score: nil
            ))
            channels.append(MatchChannel(
                channel: LiveChannel(
                    streamID: index + 1,
                    name: "\(sport.rawValue) Game Pass \(index + 1) : Away\(index) vs Home\(index)",
                    categoryID: "1",
                    addedTimestamp: added
                ),
                categoryName: "|US| \(sport.rawValue)",
                guideTitle: nil
            ))
        }

        for index in 0..<800 {
            let away = SportsTeam(name: "OtherAway\(index)", shortName: "OtherAway\(index)", abbreviation: "OA\(index)")
            let home = SportsTeam(name: "OtherHome\(index)", shortName: "OtherHome\(index)", abbreviation: "OH\(index)")
            events.append(SportsEvent(
                id: "later-\(index)",
                title: "OtherAway\(index) at OtherHome\(index)",
                sport: .ncaab,
                league: "College Basketball",
                start: base.addingTimeInterval(48 * 3600 + Double(index) * 3600),
                status: "Scheduled",
                state: "pre",
                teams: [away, home],
                broadcasts: [networks[index % networks.count]],
                score: nil
            ))
        }

        for index in 0..<39_900 {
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

        let windowIDs = Set(events.filter {
            $0.isLive || ($0.start >= now && $0.start <= now.addingTimeInterval(24 * 3600))
        }.map(\.id))
        XCTAssertEqual(windowIDs.count, 100)

        let started = Date()
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: now)
        var total = 0
        for game in events where windowIDs.contains(game.id) {
            total += index.feeds(for: game, among: events, preferredCountries: ["US"]).count
        }
        let elapsed = Date().timeIntervalSince(started)
        print("Full catalog with 900 events and 100 window lookups took \(elapsed) seconds")
        XCTAssertLessThan(elapsed, 5.0)
        XCTAssertGreaterThanOrEqual(total, 100)
    }

    // MARK: - College location aliases

    private struct FixtureTeam {
        let name: String
        let shortName: String
        let abbreviation: String
        let location: String
    }

    private func scheduleEvent(
        sport: Sport,
        id: String,
        start: Date,
        away: FixtureTeam,
        home: FixtureTeam
    ) -> SportsEvent {
        let formatter = ISO8601DateFormatter()
        let date = formatter.string(from: start)
        let raw: [String: Any] = [
            "events": [[
                "id": id,
                "name": "\(away.name) at \(home.name)",
                "date": date,
                "competitions": [[
                    "id": id,
                    "date": date,
                    "status": ["type": ["state": "pre", "shortDetail": "Scheduled"]],
                    "competitors": [
                        [
                            "homeAway": "away",
                            "team": [
                                "displayName": away.name,
                                "shortDisplayName": away.shortName,
                                "abbreviation": away.abbreviation,
                                "location": away.location
                            ]
                        ],
                        [
                            "homeAway": "home",
                            "team": [
                                "displayName": home.name,
                                "shortDisplayName": home.shortName,
                                "abbreviation": home.abbreviation,
                                "location": home.location
                            ]
                        ]
                    ]
                ] as [String: Any]]
            ] as [String: Any]]
        ]
        let data = try! JSONSerialization.data(withJSONObject: raw)
        let league = SportsScheduleClient.leagues.first { $0.sport == sport }
            ?? SportsScheduleClient.League(name: sport.rawValue, sport: sport, path: "test/\(sport.rawValue)")
        return SportsScheduleClient.parseEvents(data: data, league: league)[0]
    }

    func testCollegeLocationAliasesConfirmRealLabels() {
        let scenarios: [(label: String, away: FixtureTeam, home: FixtureTeam, start: Date)] = [
            (
                "NCAAM: Campbell vs Mississippi State @ Dec 28 7:30 PM :SEC+  10",
                FixtureTeam(name: "Campbell Fighting Camels", shortName: "Campbell", abbreviation: "CAMP", location: "Campbell"),
                FixtureTeam(name: "Mississippi State Bulldogs", shortName: "Mississippi St", abbreviation: "MSST", location: "Mississippi State"),
                utc(2026, 12, 28, 19, 30)
            ),
            (
                "Basketball: Basketball: Charleston Southern vs Old Dominion @ Dec 28 5:00 PM :Disney+ USA  36",
                FixtureTeam(name: "Charleston Southern Buccaneers", shortName: "Charleston So", abbreviation: "CHSO", location: "Charleston Southern"),
                FixtureTeam(name: "Old Dominion Monarchs", shortName: "Old Dominion", abbreviation: "ODU", location: "Old Dominion"),
                utc(2026, 12, 28, 17, 0)
            ),
            (
                "NCAAM: Jackson State vs #19 Ole Miss @ Dec 28 7:00 PM :SEC+  06",
                FixtureTeam(name: "Jackson State Tigers", shortName: "Jackson St", abbreviation: "JKST", location: "Jackson State"),
                FixtureTeam(name: "Ole Miss Rebels", shortName: "Ole Miss", abbreviation: "MISS", location: "Ole Miss"),
                utc(2026, 12, 28, 19, 0)
            ),
            (
                "NCAAM: Evergreen State vs Portland @ Dec 28 5:00 PM :ESPN+  29",
                FixtureTeam(name: "Evergreen State Geoducks", shortName: "Evergreen St", abbreviation: "EVST", location: "Evergreen State"),
                FixtureTeam(name: "Portland Pilots", shortName: "Portland", abbreviation: "PORT", location: "Portland"),
                utc(2026, 12, 28, 17, 0)
            ),
            (
                "NCAAM: Morris College vs Winthrop @ Dec 28 3:00 PM :ESPN+  24",
                FixtureTeam(name: "Morris Hornets", shortName: "Morris", abbreviation: "MORR", location: "Morris"),
                FixtureTeam(name: "Winthrop Eagles", shortName: "Winthrop", abbreviation: "WIN", location: "Winthrop"),
                utc(2026, 12, 28, 15, 0)
            )
        ]

        for (offset, scenario) in scenarios.enumerated() {
            let game = scheduleEvent(
                sport: .ncaab,
                id: "college-\(offset)",
                start: scenario.start,
                away: scenario.away,
                home: scenario.home
            )
            let channel = matchChannel(
                id: 95_000 + offset,
                name: scenario.label,
                category: "|US| Sports",
                added: scenario.start.addingTimeInterval(-3600)
            )
            let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: scenario.start)
            let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
            XCTAssertEqual(
                feeds.first { $0.channel.id == channel.channel.id }?.tier,
                .confirmed,
                scenario.label
            )
        }
    }

    func testCollegeLocationIsIgnoredForProSports() {
        let sports: [Sport] = [.nfl, .nba, .nhl, .mlb, .soccer]
        let start = utc(2026, 12, 28, 15, 0)
        let away = FixtureTeam(name: "New York Giants", shortName: "Giants", abbreviation: "NYG", location: "New York")
        let home = FixtureTeam(name: "Dallas Cowboys", shortName: "Cowboys", abbreviation: "DAL", location: "Dallas")
        for (offset, sport) in sports.enumerated() {
            let game = scheduleEvent(sport: sport, id: "pro-\(offset)", start: start, away: away, home: home)
            let channel = matchChannel(
                id: 95_100 + offset,
                name: "New York vs Dallas @ Dec 28 3:00 PM",
                category: "|US| \(sport.rawValue)",
                added: start.addingTimeInterval(-3600)
            )
            let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: start)
            let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
            XCTAssertFalse(
                feeds.contains { $0.tier == .confirmed },
                "\(sport.rawValue) must not use location: \(feeds.map(\.reason))"
            )
        }
    }

    func testCollegeSchoolSuffixAndUniversityOfMarkers() {
        let start = utc(2026, 12, 28, 15, 0)
        let game = scheduleEvent(
            sport: .ncaaf,
            id: "michigan-navy",
            start: start,
            away: FixtureTeam(name: "Michigan Wolverines", shortName: "Michigan", abbreviation: "MICH", location: "Michigan"),
            home: FixtureTeam(name: "Navy Midshipmen", shortName: "Navy", abbreviation: "NAVY", location: "Navy")
        )
        let labels = [
            "NCAAF: Michigan University vs Navy @ Dec 28 3:00 PM",
            "NCAAF: University of Michigan vs Navy @ Dec 28 3:00 PM",
            "NCAAF: Michigan College vs Navy @ Dec 28 3:00 PM"
        ]
        for (offset, label) in labels.enumerated() {
            let channel = matchChannel(
                id: 95_200 + offset,
                name: label,
                category: "|US| Sports",
                added: start.addingTimeInterval(-3600)
            )
            let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: start)
            let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
            XCTAssertEqual(feeds.first { $0.channel.id == channel.channel.id }?.tier, .confirmed, label)
        }
    }

    func testBostonCollegeAndUniversityDoNotCrossMatch() {
        let start = utc(2026, 12, 28, 19, 0)
        let harvard = FixtureTeam(name: "Harvard Crimson", shortName: "Harvard", abbreviation: "HARV", location: "Harvard")
        let buGame = scheduleEvent(
            sport: .ncaab,
            id: "bu-harvard",
            start: start,
            away: FixtureTeam(name: "Boston University Terriers", shortName: "Boston University", abbreviation: "BU", location: "Boston"),
            home: harvard
        )
        let bcGame = scheduleEvent(
            sport: .ncaab,
            id: "bc-harvard",
            start: start,
            away: FixtureTeam(name: "Boston College Eagles", shortName: "Boston College", abbreviation: "BC", location: "Boston"),
            home: harvard
        )

        func confirmed(label: String, game: SportsEvent, id: Int) -> Bool {
            let channel = matchChannel(
                id: id,
                name: label,
                category: "|US| Sports",
                added: start.addingTimeInterval(-3600)
            )
            let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: start)
            return index.feeds(for: game, among: [game], preferredCountries: ["US"])
                .contains { $0.channel.id == channel.channel.id && $0.tier == .confirmed }
        }

        XCTAssertFalse(confirmed(label: "NCAAM: Boston College vs Harvard @ Dec 28 7:00 PM", game: buGame, id: 95_300))
        XCTAssertTrue(confirmed(label: "NCAAM: Boston University vs Harvard @ Dec 28 7:00 PM", game: buGame, id: 95_301))
        XCTAssertFalse(confirmed(label: "NCAAM: Boston University vs Harvard @ Dec 28 7:00 PM", game: bcGame, id: 95_302))
        XCTAssertTrue(confirmed(label: "NCAAM: Boston College vs Harvard @ Dec 28 7:00 PM", game: bcGame, id: 95_303))
    }

    func testCollegeLocationRespectsLeadingQualifiersAndFollowers() {
        let start = utc(2026, 12, 28, 19, 0)
        let duke = FixtureTeam(name: "Duke Blue Devils", shortName: "Duke", abbreviation: "DUKE", location: "Durham")
        let cases: [(label: String, team: FixtureTeam)] = [
            (
                "NCAAM: Western Michigan vs Duke @ Dec 28 7:00 PM",
                FixtureTeam(name: "Michigan Wolverines", shortName: "Michigan", abbreviation: "MICH", location: "Michigan")
            ),
            (
                "NCAAM: Mississippi Valley State vs Duke @ Dec 28 7:00 PM",
                FixtureTeam(name: "Mississippi State Bulldogs", shortName: "Mississippi St", abbreviation: "MSST", location: "Mississippi State")
            ),
            (
                "NCAAM: Portland State vs Duke @ Dec 28 7:00 PM",
                FixtureTeam(name: "Portland Pilots", shortName: "Portland", abbreviation: "PORT", location: "Portland")
            ),
            (
                "NCAAM: Mississippi State vs Duke @ Dec 28 7:00 PM",
                FixtureTeam(name: "Ole Miss Rebels", shortName: "Ole Miss", abbreviation: "MISS", location: "Ole Miss")
            )
        ]
        for (offset, item) in cases.enumerated() {
            let game = scheduleEvent(
                sport: .ncaab,
                id: "negative-\(offset)",
                start: start,
                away: item.team,
                home: duke
            )
            let channel = matchChannel(
                id: 95_400 + offset,
                name: item.label,
                category: "|US| Sports",
                added: start.addingTimeInterval(-3600)
            )
            let index = ChannelMatchIndex(channels: [channel], programmes: [:], now: start)
            let feeds = index.feeds(for: game, among: [game], preferredCountries: ["US"])
            XCTAssertFalse(
                feeds.contains { $0.channel.id == channel.channel.id && $0.tier == .confirmed },
                item.label
            )
        }
    }

    // MARK: - Alternate views

    func testAlternateViewsStayConfirmedAndRankAfterNormalConfirmedFeeds() {
        let start = SundaySlateFixture.now

        let cavaliers = team("Cleveland Cavaliers", "Cavaliers", "CLE")
        let celtics = team("Boston Celtics", "Celtics", "BOS")
        let cleBos = event(
            id: "cle-bos-alt",
            title: "Cleveland Cavaliers at Boston Celtics",
            sport: .nba,
            league: "NBA",
            start: start,
            teams: [cavaliers, celtics],
            broadcasts: []
        )
        let normal = matchChannel(
            id: 96_001,
            name: "Cleveland Cavaliers vs Boston Celtics",
            category: "|US| NBA",
            added: start
        )
        let foreignNormal = matchChannel(
            id: 96_002,
            name: "|FR| Cleveland Cavaliers vs Boston Celtics",
            category: "|FR| NBA",
            added: start
        )
        let altLabels = [
            "Action Cams CLE vs BOS 4K",
            "Action Cam CLE vs BOS 4K",
            "Performance View CLE vs BOS 4K",
            "Rail Cam CLE vs BOS 4K",
            "Star Cam CLE vs BOS 4K",
            "Coaches Film CLE vs BOS 4K",
            "All 22 CLE vs BOS 4K",
            "Manningcast CLE vs BOS 4K",
            "Alt Cast CLE vs BOS 4K",
            "Altcast CLE vs BOS 4K"
        ]
        let altChannels = altLabels.enumerated().map { offset, name in
            matchChannel(id: 96_100 + offset, name: name, category: "|US| NBA", added: start)
        }
        let channels = [normal, foreignNormal] + altChannels
        let index = ChannelMatchIndex(channels: channels, programmes: [:], now: start)
        let feeds = index.feeds(for: cleBos, among: [cleBos], preferredCountries: ["US"])
        let normalIDs = Set([normal.channel.id, foreignNormal.channel.id])
        let altIDs = Set(altChannels.map(\.channel.id))
        XCTAssertEqual(Set(feeds.filter { $0.tier == .confirmed }.map(\.channel.id)), normalIDs.union(altIDs))
        XCTAssertEqual(feeds.prefix(2).map(\.channel.id), [normal.channel.id, foreignNormal.channel.id])
        XCTAssertEqual(Set(feeds.dropFirst(2).map(\.channel.id)), altIDs)
        XCTAssertTrue(feeds.allSatisfy { $0.tier == .confirmed })

        let timberwolves = team("Minnesota Timberwolves", "Timberwolves", "MIN")
        let nuggets = team("Denver Nuggets", "Nuggets", "DEN")
        let minDen = event(
            id: "min-den-alt",
            title: "Minnesota Timberwolves at Denver Nuggets",
            sport: .nba,
            league: "NBA",
            start: start,
            teams: [timberwolves, nuggets],
            broadcasts: []
        )
        let normalMinDen = matchChannel(
            id: 96_200,
            name: "Minnesota Timberwolves vs Denver Nuggets",
            category: "|US| NBA",
            added: start
        )
        let performanceView = matchChannel(
            id: 96_201,
            name: "Performance View MIN vs DEN FHD",
            category: "|US| NBA",
            added: start
        )
        let minDenIndex = ChannelMatchIndex(
            channels: [performanceView, normalMinDen],
            programmes: [:],
            now: start
        )
        let minDenFeeds = minDenIndex.feeds(for: minDen, among: [minDen], preferredCountries: ["US"])
        XCTAssertEqual(minDenFeeds.map(\.channel.id), [normalMinDen.channel.id, performanceView.channel.id])
        XCTAssertEqual(minDenFeeds.first { $0.channel.id == performanceView.channel.id }?.tier, .confirmed)
    }
}
