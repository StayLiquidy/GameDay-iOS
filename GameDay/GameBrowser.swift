import Foundation

struct FavoriteTeam: Codable, Hashable, Sendable {
    let sport: Sport
    let name: String
}

struct GameSection: Identifiable, Sendable {
    let id: String
    let title: String
    let events: [SportsEvent]
}

enum GameSections {
    private struct KickoffKey: Hashable {
        let year: Int
        let month: Int
        let day: Int
        let hour: Int
        let minute: Int
    }

    private static let prioritySports: [Sport] = [.nfl, .ncaaf, .nba, .nhl, .ncaab]

    private static let sportOrder: [Sport] = {
        let priorities = prioritySports
        let others = Sport.allCases.filter { $0 != .all && !priorities.contains($0) }
        return priorities + others
    }()

    static func build(
        events: [SportsEvent],
        favorites: Set<FavoriteTeam>,
        matches: [String: [MatchedFeed]],
        now: Date,
        calendar: Calendar
    ) -> [GameSection] {
        guard !events.isEmpty else { return [] }

        var favoriteNames: [Sport: Set<String>] = [:]
        for favorite in favorites {
            let normalized = SportsText.normalize(favorite.name)
            guard !normalized.isEmpty else { continue }
            favoriteNames[favorite.sport, default: []].insert(normalized)
        }

        var favoriteEvents: [SportsEvent] = []
        var liveEvents: [SportsEvent] = []
        var soonEvents: [SportsEvent] = []
        var kickoffGroups: [KickoffKey: [SportsEvent]] = [:]
        var finishedEvents: [SportsEvent] = []
        let soonCutoff = now.addingTimeInterval(3 * 3600)

        for event in events {
            if isFavorite(event, favoriteNames: favoriteNames) {
                favoriteEvents.append(event)
            } else if event.isLive {
                liveEvents.append(event)
            } else if event.state == "post" {
                finishedEvents.append(event)
            } else if event.start >= now && event.start <= soonCutoff {
                soonEvents.append(event)
            } else {
                let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: event.start)
                let key = KickoffKey(
                    year: parts.year ?? 0,
                    month: parts.month ?? 0,
                    day: parts.day ?? 0,
                    hour: parts.hour ?? 0,
                    minute: parts.minute ?? 0
                )
                kickoffGroups[key, default: []].append(event)
            }
        }

        var confirmedIDs = Set<String>()
        confirmedIDs.reserveCapacity(matches.count)
        for (id, feeds) in matches where feeds.contains(where: { $0.tier == .confirmed }) {
            confirmedIDs.insert(id)
        }

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE h:mm a"

        var sections: [GameSection] = []
        sections.reserveCapacity(8)
        func append(_ id: String, _ title: String, _ group: [SportsEvent], newestFirst: Bool = false) {
            guard !group.isEmpty else { return }
            let sorted = sort(group, confirmedIDs: confirmedIDs, newestFirst: newestFirst)
            sections.append(GameSection(id: id, title: title, events: sorted))
        }

        append("favorites", "Favorites", favoriteEvents)
        append("live", "Live Now", liveEvents)
        append("starting-soon", "Starting Soon", soonEvents)

        let orderedKeys = kickoffGroups.keys.sorted { left, right in
            if left.year != right.year { return left.year < right.year }
            if left.month != right.month { return left.month < right.month }
            if left.day != right.day { return left.day < right.day }
            if left.hour != right.hour { return left.hour < right.hour }
            return left.minute < right.minute
        }
        for key in orderedKeys {
            guard let group = kickoffGroups[key], !group.isEmpty else { continue }
            let representative = calendar.date(from: DateComponents(
                year: key.year, month: key.month, day: key.day, hour: key.hour, minute: key.minute
            )) ?? group[0].start
            let time = formatter.string(from: representative)
            let count = group.count
            let id = String(
                format: "kickoff-%04d-%02d-%02d-%02d-%02d",
                key.year, key.month, key.day, key.hour, key.minute
            )
            let title = "\(time) · \(count) \(count == 1 ? "game" : "games")"
            append(id, title, group)
        }

        append("finished", "Finished", finishedEvents, newestFirst: true)
        return sections
    }

    private static func isFavorite(_ event: SportsEvent, favoriteNames: [Sport: Set<String>]) -> Bool {
        guard let names = favoriteNames[event.sport], !names.isEmpty else { return false }
        return event.teams.contains { team in
            let full = SportsText.normalize(team.name)
            if !full.isEmpty, names.contains(full) { return true }
            let short = SportsText.normalize(team.shortName)
            return !short.isEmpty && names.contains(short)
        }
    }

    private static func sportRank(_ sport: Sport) -> Int {
        sportOrder.firstIndex(of: sport) ?? sportOrder.count
    }

    private static func sort(
        _ events: [SportsEvent],
        confirmedIDs: Set<String>,
        newestFirst: Bool
    ) -> [SportsEvent] {
        events.sorted { left, right in
            if left.start != right.start {
                return newestFirst ? left.start > right.start : left.start < right.start
            }
            let leftRank = sportRank(left.sport)
            let rightRank = sportRank(right.sport)
            if leftRank != rightRank { return leftRank < rightRank }
            let leftConfirmed = confirmedIDs.contains(left.id)
            let rightConfirmed = confirmedIDs.contains(right.id)
            if leftConfirmed != rightConfirmed { return leftConfirmed }
            let titleOrder = left.title.localizedCaseInsensitiveCompare(right.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return left.id < right.id
        }
    }
}
