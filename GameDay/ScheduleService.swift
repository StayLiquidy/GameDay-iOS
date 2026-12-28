import Foundation

actor SportsScheduleClient {
    struct League: Sendable {
        let name: String
        let sport: Sport
        let path: String
        let groups: String?
        let historyDays: Int

        init(name: String, sport: Sport, path: String, groups: String? = nil, historyDays: Int = 1) {
            self.name = name
            self.sport = sport
            self.path = path
            self.groups = groups
            self.historyDays = historyDays
        }
    }

    static let leagues: [League] = [
        League(name: "NFL", sport: .nfl, path: "football/nfl", historyDays: 7),
        League(name: "College Football", sport: .ncaaf, path: "football/college-football", groups: "80", historyDays: 7),
        League(name: "Formula 1", sport: .racing, path: "racing/f1"),
        League(name: "NASCAR Cup", sport: .racing, path: "racing/nascar-premier"),
        League(name: "IndyCar", sport: .racing, path: "racing/irl"),
        League(name: "NHL", sport: .nhl, path: "hockey/nhl"),
        League(name: "Premier League", sport: .soccer, path: "soccer/eng.1"),
        League(name: "La Liga", sport: .soccer, path: "soccer/esp.1"),
        League(name: "MLS", sport: .soccer, path: "soccer/usa.1"),
        League(name: "Champions League", sport: .soccer, path: "soccer/uefa.champions"),
        League(name: "NBA", sport: .nba, path: "basketball/nba"),
        League(name: "College Basketball", sport: .ncaab, path: "basketball/mens-college-basketball", groups: "50"),
        League(name: "MLB", sport: .mlb, path: "baseball/mlb"),
        League(name: "UFC", sport: .ufc, path: "mma/ufc")
    ]

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = ["Accept": "application/json", "User-Agent": "GameDay/0.1 (iPhone)"]
        session = URLSession(configuration: configuration)
    }

    func fetchEvents() async -> [SportsEvent] {
        let session = self.session
        return await Self.fetchEvents(leagues: Self.leagues, now: Date()) { date, league in
            (try? await Self.fetchDay(date, league: league, session: session)) ?? []
        }
    }

    /// A small current-day refresh used while the game browser is visible so
    /// live/final transitions do not wait for the full schedule refresh.
    func fetchCurrentEvents() async -> [SportsEvent] {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        let today = formatter.string(from: Date())
        let session = self.session

        return await withTaskGroup(of: [SportsEvent].self) { group in
            for league in Self.leagues {
                group.addTask {
                    (try? await Self.fetchDay(today, league: league, session: session)) ?? []
                }
            }
            var unique: [String: SportsEvent] = [:]
            for await events in group {
                for event in events { unique[event.id] = event }
            }
            return unique.values.sorted { $0.start < $1.start }
        }
    }

    static func dateStrings(historyDays: Int, now: Date) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        return (-historyDays...7).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: now).map(formatter.string(from:))
        }
    }

    /// Fetches each day one at a time per league. ESPN rejects date ranges for
    /// college basketball, and launching every day at once made it throttle us.
    static func fetchEvents(
        leagues: [League],
        now: Date,
        fetchDay: @escaping @Sendable (String, League) async -> [SportsEvent]
    ) async -> [SportsEvent] {
        await withTaskGroup(of: [SportsEvent].self) { group in
            for league in leagues {
                group.addTask {
                    var unique: [String: SportsEvent] = [:]
                    for date in Self.dateStrings(historyDays: league.historyDays, now: now) {
                        for event in await fetchDay(date, league) {
                            unique[event.id] = event
                        }
                    }
                    return Array(unique.values)
                }
            }
            var result: [SportsEvent] = []
            for await events in group { result.append(contentsOf: events) }
            return result.sorted { left, right in
                if left.start != right.start { return left.start < right.start }
                return left.id < right.id
            }
        }
    }

    static func dayURL(date: String, league: League) -> URL {
        var components = URLComponents(string: "https://site.api.espn.com/apis/site/v2/sports/\(league.path)/scoreboard")!
        components.queryItems = [
            URLQueryItem(name: "dates", value: date),
            URLQueryItem(name: "limit", value: "1000")
        ]
        if let groups = league.groups { components.queryItems?.append(URLQueryItem(name: "groups", value: groups)) }
        return components.url!
    }

    static func fetchDay(_ date: String, league: League, session: URLSession) async throws -> [SportsEvent] {
        let (data, response) = try await session.data(from: dayURL(date: date, league: league))
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode), data.count <= 16 * 1024 * 1024 else { return [] }
        return parseEvents(data: data, league: league)
    }

    static func parseEvents(data: Data, league: League) -> [SportsEvent] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = root["events"] as? [[String: Any]] else { return [] }
        return rows.flatMap { parse(raw: $0, league: league) }
    }

    static func parse(raw: [String: Any], league: League) -> [SportsEvent] {
        if league.sport == .ufc {
            return parseUFCCard(raw: raw, league: league).map { [$0] } ?? []
        }

        let rawID = String(describing: raw["id"] ?? UUID().uuidString)
        let rawTitle = raw["name"] as? String ?? "Unnamed event"
        let competitions = (raw["competitions"] as? [[String: Any]]) ?? [[:]]
        let selected = league.sport == .racing ? competitions : Array(competitions.prefix(1))

        return selected.compactMap { competition in
            let competitionID = String(describing: competition["id"] ?? rawID)
            let dateValue = (competition["date"] as? String) ?? (raw["date"] as? String) ?? ""
            guard let start = parseDate(dateValue) else { return nil }

            let statusRoot = (competition["status"] as? [String: Any]) ?? (raw["status"] as? [String: Any]) ?? [:]
            let state = statusState(statusRoot)
            let status = statusDetail(statusRoot) ?? "Scheduled"
            let competitors = competition["competitors"] as? [[String: Any]] ?? []
            let teams = league.sport == .racing ? [] : competitors.compactMap { item -> SportsTeam? in
                guard let team = item["team"] as? [String: Any] else { return nil }
                let rawLocation = (team["location"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return SportsTeam(
                    name: team["displayName"] as? String ?? "",
                    shortName: team["shortDisplayName"] as? String ?? "",
                    abbreviation: team["abbreviation"] as? String ?? "",
                    location: rawLocation?.isEmpty == false ? rawLocation : nil
                )
            }

            var title = rawTitle
            if let firstTeam = teams.first?.shortName, !firstTeam.isEmpty {
                let duplicatedPrefix = "\(firstTeam) \(firstTeam)"
                if title.localizedCaseInsensitiveCompare(duplicatedPrefix) == .orderedSame {
                    title = firstTeam
                } else if title.lowercased().hasPrefix(duplicatedPrefix.lowercased() + " ") {
                    title.removeFirst(firstTeam.count + 1)
                }
            }
            if league.sport == .racing, let type = competition["type"] as? [String: Any] {
                let sessionName = (type["text"] as? String) ?? (type["abbreviation"] as? String) ?? ""
                if !sessionName.isEmpty { title += " · \(sessionName)" }
            }

            let broadcasts = (competition["broadcasts"] as? [[String: Any]] ?? []).flatMap { $0["names"] as? [String] ?? [] }
            let score = scoreText(competitors: competitors, state: state)
            return SportsEvent(
                id: "espn:\(league.path):\(rawID):\(competitionID)",
                title: title,
                sport: league.sport,
                league: league.name,
                start: start,
                status: status,
                state: state,
                teams: teams,
                broadcasts: Array(Set(broadcasts)).sorted(),
                score: score
            )
        }
    }

    private static func parseUFCCard(raw: [String: Any], league: League) -> SportsEvent? {
        let rawID = String(describing: raw["id"] ?? UUID().uuidString)
        let title = raw["name"] as? String ?? "Unnamed event"
        let competitions = raw["competitions"] as? [[String: Any]] ?? []
        let rawStatusRoot = raw["status"] as? [String: Any] ?? [:]
        var starts: [Date] = []
        var states: [String] = []
        var liveStatus: String?
        var broadcasts = Set<String>()

        for competition in competitions {
            let dateValue = (competition["date"] as? String) ?? (raw["date"] as? String) ?? ""
            if let start = parseDate(dateValue) { starts.append(start) }
            let statusRoot = (competition["status"] as? [String: Any]) ?? rawStatusRoot
            let state = statusState(statusRoot)
            states.append(state)
            if state == "in", liveStatus == nil, let detail = statusDetail(statusRoot) {
                liveStatus = detail
            }
            for broadcast in competition["broadcasts"] as? [[String: Any]] ?? [] {
                for name in broadcast["names"] as? [String] ?? [] { broadcasts.insert(name) }
            }
        }
        for broadcast in raw["broadcasts"] as? [[String: Any]] ?? [] {
            for name in broadcast["names"] as? [String] ?? [] { broadcasts.insert(name) }
        }
        if let names = raw["broadcasts"] as? [String] {
            broadcasts.formUnion(names)
        }

        let rawDate = raw["date"] as? String ?? ""
        guard let start = starts.min() ?? parseDate(rawDate) else { return nil }

        let state: String
        if states.isEmpty {
            state = statusState(rawStatusRoot)
        } else if states.allSatisfy({ $0 == "post" }) {
            state = "post"
        } else if states.contains("in") || states.contains("post") {
            state = "in"
        } else {
            state = "pre"
        }

        let status: String
        switch state {
        case "post":
            status = "Final"
        case "in":
            status = liveStatus ?? "Live"
        default:
            status = statusDetail(rawStatusRoot) ?? "Scheduled"
        }

        return SportsEvent(
            id: "espn:\(league.path):\(rawID)",
            title: title,
            sport: league.sport,
            league: league.name,
            start: start,
            status: status,
            state: state,
            teams: [],
            broadcasts: broadcasts.sorted(),
            score: nil
        )
    }

    private static func statusState(_ statusRoot: [String: Any]) -> String {
        let type = statusRoot["type"] as? [String: Any] ?? [:]
        return type["state"] as? String ?? "pre"
    }

    private static func statusDetail(_ statusRoot: [String: Any]) -> String? {
        let type = statusRoot["type"] as? [String: Any] ?? [:]
        return (type["shortDetail"] as? String) ?? (type["description"] as? String)
    }

    private static func scoreText(competitors: [[String: Any]], state: String) -> String? {
        guard state == "in" || state == "post" else { return nil }
        let rows = competitors.compactMap { item -> String? in
            guard let team = item["team"] as? [String: Any] else { return nil }
            let name = (team["abbreviation"] as? String) ?? (team["shortDisplayName"] as? String) ?? "?"
            let rawScore = item["score"]
            let score: String
            if let value = rawScore as? String { score = value }
            else if let value = rawScore as? NSNumber { score = value.stringValue }
            else if let value = rawScore as? [String: Any] { score = String(describing: value["displayValue"] ?? value["value"] ?? "") }
            else { return nil }
            return "\(name) \(score)"
        }
        guard rows.count == 2 else { return nil }
        return rows.joined(separator: " — ")
    }

    static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value) {
            return date
        }

        // ESPN commonly returns minute-precision timestamps such as
        // "2026-09-20T17:00Z", which ISO8601DateFormatter rejects on iOS.
        let minutePrecision = DateFormatter()
        minutePrecision.locale = Locale(identifier: "en_US_POSIX")
        minutePrecision.calendar = Calendar(identifier: .gregorian)
        minutePrecision.timeZone = TimeZone(secondsFromGMT: 0)
        minutePrecision.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return minutePrecision.date(from: value)
    }
}

struct CachedSchedule: Codable, Sendable {
    let events: [SportsEvent]
    let lastRefresh: Date?
}

final class ScheduleDefaultsBox: @unchecked Sendable {
    let defaults: UserDefaults

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }
}

actor ScheduleCacheStore {
    nonisolated let fileURL: URL
    private let defaults: UserDefaults
    private static let legacyEventsKey = "scheduleEvents"
    private static let legacyRefreshKey = "lastScheduleRefresh"

    init(directory: URL? = nil, defaultsBox: ScheduleDefaultsBox? = nil) {
        let base: URL
        if let directory {
            base = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            base = appSupport.appendingPathComponent("GameDay", isDirectory: true)
        }
        fileURL = base.appendingPathComponent("schedule.json")
        defaults = (defaultsBox ?? ScheduleDefaultsBox(.standard)).defaults
    }

    func load() -> CachedSchedule {
        let hasLegacyEvents = defaults.object(forKey: Self.legacyEventsKey) != nil
        let hasLegacyRefresh = defaults.object(forKey: Self.legacyRefreshKey) != nil
        if hasLegacyEvents || hasLegacyRefresh {
            var events: [SportsEvent] = []
            var decoded = false
            if let data = defaults.data(forKey: Self.legacyEventsKey),
               let value = try? JSONDecoder().decode([SportsEvent].self, from: data) {
                events = value
                decoded = true
            }
            let refresh = decoded ? defaults.object(forKey: Self.legacyRefreshKey) as? Date : nil
            defaults.removeObject(forKey: Self.legacyEventsKey)
            defaults.removeObject(forKey: Self.legacyRefreshKey)
            let cache = CachedSchedule(events: events, lastRefresh: refresh)
            if decoded { write(cache) }
            return cache
        }
        guard let data = try? Data(contentsOf: fileURL),
              let cache = try? JSONDecoder().decode(CachedSchedule.self, from: data) else {
            return CachedSchedule(events: [], lastRefresh: nil)
        }
        return cache
    }

    func save(events: [SportsEvent], lastRefresh: Date?) {
        write(CachedSchedule(events: events, lastRefresh: lastRefresh))
    }

    private func write(_ cache: CachedSchedule) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(cache)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // A failed cache write must never affect the schedule already in memory.
        }
    }
}
