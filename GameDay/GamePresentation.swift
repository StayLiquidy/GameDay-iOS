import Foundation

/// What a game row says about finding a channel. `nil` means the game has not
/// been checked yet, which is different from having no feed.
enum FeedStatus: Equatable, Sendable {
    case ready
    case likely
    case noFeed

    init?(feeds: [MatchedFeed]?) {
        guard let feeds else { return nil }
        if feeds.contains(where: { $0.tier == .confirmed }) {
            self = .ready
        } else if feeds.contains(where: { $0.tier == .likely }) {
            self = .likely
        } else {
            self = .noFeed
        }
    }

    var label: String {
        switch self {
        case .ready: "Feed ready"
        case .likely: "Likely feed"
        case .noFeed: "No feed yet"
        }
    }

    var symbol: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .likely: "questionmark.circle"
        case .noFeed: "minus.circle"
        }
    }
}

enum GamePresentation {
    /// Away team first. ESPN lists the home team first, so the event title
    /// ("Away at Home") decides the order.
    static func matchup(_ event: SportsEvent) -> [SportsTeam] {
        guard event.teams.count == 2 else { return event.teams }
        let first = event.title.range(of: event.teams[0].name)?.lowerBound
        let second = event.title.range(of: event.teams[1].name)?.lowerBound
        if let first, let second, first < second { return event.teams }
        return [event.teams[1], event.teams[0]]
    }

    /// Reads one team's points out of a score such as "DET 17 — CHI 14".
    static func teamScore(for team: SportsTeam, in score: String) -> String? {
        for part in score.components(separatedBy: " — ") {
            for name in [team.abbreviation, team.shortName] where !name.isEmpty {
                if part.hasPrefix(name + " ") { return String(part.dropFirst(name.count + 1)) }
            }
        }
        return nil
    }

    static func shortName(_ team: SportsTeam) -> String {
        team.shortName.isEmpty ? team.name : team.shortName
    }

    static func timeText(_ event: SportsEvent, now: Date, calendar: Calendar = .current) -> String {
        if event.isLive { return event.status }
        if event.state == "post" { return event.status.isEmpty ? "Final" : event.status }
        // Built from components: a DateFormatter per row would cost frames while scrolling.
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: event.start)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let clock = "\((hour + 11) % 12 + 1):\(minute < 10 ? "0" : "")\(minute) \(hour < 12 ? "AM" : "PM")"
        if calendar.isDate(event.start, inSameDayAs: now) { return clock }
        let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return "\(weekdays[((parts.weekday ?? 1) - 1) % 7]) \(clock)"
    }

    static func accessibilityLabel(
        _ event: SportsEvent,
        status: FeedStatus?,
        showScore: Bool,
        favorites: Set<FavoriteTeam>,
        now: Date,
        calendar: Calendar = .current
    ) -> String {
        var parts: [String] = []
        let teams = matchup(event)
        if teams.count == 2 {
            let spoken = teams.map { team -> String in
                guard showScore, let score = event.score, let points = teamScore(for: team, in: score) else { return team.name }
                return "\(team.name) \(points)"
            }
            parts.append(spoken.joined(separator: " at "))
        } else {
            parts.append(event.title)
        }
        if teams.contains(where: { favorites.contains(FavoriteTeam(sport: event.sport, name: $0.name)) }) {
            parts.append("favorite")
        }
        if event.isLive { parts.append("live") }
        parts.append(timeText(event, now: now, calendar: calendar))
        if !event.broadcasts.isEmpty { parts.append("on \(event.broadcasts.joined(separator: " and "))") }
        if let status { parts.append(status.label.lowercased()) }
        return parts.joined(separator: ", ") + "."
    }
}

enum GameListFilter {
    static func searchKeys(_ sections: [GameSection]) -> [String: String] {
        var keys: [String: String] = [:]
        for section in sections {
            for event in section.events {
                let teams = event.teams.map(\.name).joined(separator: " ")
                keys[event.id] = SportsText.normalize("\(event.title) \(event.league) \(teams)")
            }
        }
        return keys
    }

    /// `query` must already be normalized with `SportsText.normalize`.
    static func apply(
        _ sections: [GameSection],
        sport: Sport,
        query: String,
        searchKeys: [String: String]
    ) -> [GameSection] {
        guard sport != .all || !query.isEmpty else { return sections }
        return sections.compactMap { section in
            let events = section.events.filter { event in
                (sport == .all || event.sport == sport) &&
                (query.isEmpty || searchKeys[event.id]?.contains(query) == true)
            }
            guard !events.isEmpty else { return nil }
            return GameSection(id: section.id, title: recounted(section.title, events.count), events: events)
        }
    }

    /// Keeps a "· 8 games" suffix true after filtering.
    private static func recounted(_ title: String, _ count: Int) -> String {
        guard title.hasSuffix(" game") || title.hasSuffix(" games"),
              let separator = title.range(of: " · ", options: .backwards) else { return title }
        return "\(title[..<separator.lowerBound]) · \(count) \(count == 1 ? "game" : "games")"
    }

    static func sports(in sections: [GameSection]) -> [Sport] {
        let present = Set(sections.flatMap { $0.events.map(\.sport) })
        return [.all] + Sport.allCases.filter { $0 != .all && present.contains($0) }
    }

    static func collapsesByDefault(_ section: GameSection) -> Bool {
        section.id == "finished" && section.events.count > 5
    }
}

/// Which feed the game screen offers. It follows the best match until the user
/// presses Play or picks a feed, then never changes on its own.
struct FeedSelection {
    private(set) var feeds: [MatchedFeed] = []
    private(set) var selected: MatchedFeed?
    private var committed = false

    var backups: [MatchedFeed] { others(.confirmed) }
    var likely: [MatchedFeed] { others(.likely) }
    var possible: [MatchedFeed] { others(.possible) }

    private func others(_ tier: FeedTier) -> [MatchedFeed] {
        feeds.filter { $0.tier == tier && $0.id != selected?.id }
    }

    mutating func update(_ newFeeds: [MatchedFeed]) {
        feeds = newFeeds
        guard !committed else { return }
        selected = newFeeds.first { $0.tier == .confirmed } ?? newFeeds.first { $0.tier == .likely }
    }

    mutating func commit() {
        if selected != nil { committed = true }
    }

    mutating func pick(_ feed: MatchedFeed) {
        selected = feed
        committed = true
    }

    /// The feed after the selected one, or `nil` when there is nowhere to go.
    func next() -> MatchedFeed? {
        let includePossible = selected?.tier == .possible
        let cycle = feeds.filter { includePossible || $0.tier != .possible }
        guard !cycle.isEmpty else { return nil }
        let current = cycle.firstIndex { $0.id == selected?.id } ?? -1
        let next = cycle[(current + 1) % cycle.count]
        return next.id == selected?.id ? nil : next
    }
}
