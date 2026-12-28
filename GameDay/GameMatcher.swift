import Foundation

enum FeedTier: Int, Comparable, Sendable {
    case possible = 0
    case likely = 1
    case confirmed = 2

    static func < (lhs: FeedTier, rhs: FeedTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct MatchChannel: Sendable {
    let channel: LiveChannel
    let categoryName: String
    let guideTitle: String?
}

private struct CompiledRegexBox: @unchecked Sendable {
    let expression: NSRegularExpression

    init(_ pattern: String, options: NSRegularExpression.Options = []) {
        expression = try! NSRegularExpression(pattern: pattern, options: options)
    }

    func matches(_ text: String) -> Bool {
        expression.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }
}

private struct TeamPattern: Sendable {
    let aliases: [[String]]
    let abbreviation: String

    init(team: SportsTeam) {
        let full = MatchText.tokens(team.name)
        let short = MatchText.tokens(team.shortName)
        let abbreviationTokens = MatchText.tokens(team.abbreviation)
        let abbreviation = abbreviationTokens.first ?? ""

        var values = Set<[String]>()
        if !full.isEmpty { values.insert(full) }
        if !short.isEmpty { values.insert(short) }
        if !full.isEmpty, !short.isEmpty, full.count > short.count, Array(full.prefix(short.count)) == short {
            let remainder = Array(full.dropFirst(short.count))
            if !remainder.isEmpty { values.insert(remainder) }
        }
        if short.isEmpty, let last = full.last, full.count > 1 {
            values.insert([last])
        }
        let combined = MatchText.tokens("\(team.name) \(team.shortName)")
        for (key, aliases) in TeamPattern.nicknameAliases {
            let keyTokens = MatchText.tokens(key)
            if MatchText.containsPhrase(keyTokens, in: full) || MatchText.containsPhrase(keyTokens, in: combined) {
                for alias in aliases {
                    let tokens = MatchText.tokens(alias)
                    if !tokens.isEmpty { values.insert(tokens) }
                }
            }
        }
        if !abbreviation.isEmpty {
            let abbreviationAlias = [abbreviation]
            if short != abbreviationAlias || short.isEmpty {
                values.remove(abbreviationAlias)
            }
        }
        self.aliases = values.filter { !$0.isEmpty }
        self.abbreviation = abbreviation
    }

    private static let nicknameAliases: [String: [String]] = [
        "buccaneers": ["bucs"],
        "49ers": ["niners", "forty niners"],
        "manchester united": ["man utd", "man united"],
        "manchester city": ["man city"]
    ]
}

private enum MatchText {
    static func folded(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) {
            return text.lowercased()
        }
        return text
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static let dashCharacters: Set<Character> = ["-", "–", "—", "−"]

    static func tokens(_ text: String) -> [String] {
        let folded = folded(text)
        var result: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty {
                result.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        for character in folded {
            if character.isLetter || character.isNumber {
                current.append(character)
            } else if character == "@" {
                flush()
                result.append("@")
            } else if dashCharacters.contains(character) {
                flush()
                result.append("-")
            } else if character == "|" {
                flush()
                result.append("|")
            } else if character == "'" || character == "’" {
                continue
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    static func containsPhrase(_ phrase: [String], in tokens: [String]) -> Bool {
        guard !phrase.isEmpty, tokens.count >= phrase.count else { return false }
        let limit = tokens.count - phrase.count
        var start = 0
        while start <= limit {
            var matches = true
            for offset in 0..<phrase.count where tokens[start + offset] != phrase[offset] {
                matches = false
                break
            }
            if matches { return true }
            start += 1
        }
        return false
    }

    static func matches(_ phrase: [String], at start: Int, in tokens: [String]) -> Bool {
        guard start >= 0, start + phrase.count <= tokens.count else { return false }
        for offset in 0..<phrase.count where tokens[start + offset] != phrase[offset] {
            return false
        }
        return true
    }

    static func teamHits(patterns: [TeamPattern], tokens: [String], skipPrefixShadow: Bool) -> [Bool] {
        var hits = [Bool](repeating: false, count: patterns.count)
        if patterns.count >= 2 {
            let first = patterns[0].abbreviation
            let second = patterns[1].abbreviation
            if !first.isEmpty, !second.isEmpty, tokens.count >= 3 {
                var index = 0
                while index + 2 < tokens.count {
                    let separator = tokens[index + 1]
                    if separator == "@" || separator == "-" || separator == "vs" || separator == "v" || separator == "at" {
                        let left = tokens[index]
                        let right = tokens[index + 2]
                        if (left == first && right == second) || (left == second && right == first) {
                            hits[0] = true
                            hits[1] = true
                        }
                    }
                    index += 1
                }
            }
        }
        for (index, pattern) in patterns.enumerated() where !hits[index] {
            for alias in pattern.aliases where aliasMatches(alias: alias, owner: index, patterns: patterns, tokens: tokens, skipShadow: skipPrefixShadow) {
                hits[index] = true
                break
            }
        }
        return hits
    }

    private static func aliasMatches(
        alias: [String],
        owner: Int,
        patterns: [TeamPattern],
        tokens: [String],
        skipShadow: Bool
    ) -> Bool {
        guard !alias.isEmpty, tokens.count >= alias.count else { return false }
        let limit = tokens.count - alias.count
        var start = 0
        while start <= limit {
            if matches(alias, at: start, in: tokens) {
                if skipShadow || occurrenceIsValid(alias: alias, owner: owner, at: start, patterns: patterns, tokens: tokens) {
                    return true
                }
            }
            start += 1
        }
        return false
    }

    private static func occurrenceIsValid(
        alias: [String],
        owner: Int,
        at start: Int,
        patterns: [TeamPattern],
        tokens: [String]
    ) -> Bool {
        for longer in patterns[owner].aliases where longer.count > alias.count && longer.starts(with: alias) {
            if matches(longer, at: start, in: tokens) { return true }
        }
        let end = start + alias.count
        guard end < tokens.count else { return true }
        let next = tokens[end]
        if allowedFollowers.contains(next) { return true }
        if next.contains(where: { $0.isNumber }) { return true }
        for pattern in patterns {
            for otherAlias in pattern.aliases where otherAlias.first == next {
                if matches(otherAlias, at: end, in: tokens) { return true }
            }
        }
        return false
    }

    private static let allowedFollowers: Set<String> = [
        "|", "@", "-", "vs", "v", "at", "and", "the", "of",
        "cbs", "nbc", "abc", "fox", "espn", "espn+", "fs1", "fs2", "nfl", "nfln", "ncaaf", "ncaab",
        "nba", "wnba", "nhl", "mlb", "ufc", "mma", "soccer", "football", "basketball", "hockey",
        "baseball", "sports", "sport", "network", "hd", "fhd", "uhd", "4k", "1080", "720", "live",
        "tv", "channel", "ppv", "event", "events", "stream", "game", "pass", "plus",
        "am", "pm", "et", "est", "edt", "ct", "cst", "pt", "pst", "mt", "mst", "gmt", "utc",
        "uk", "us", "ca", "usa", "canada",
        "mon", "tue", "wed", "thu", "fri", "sat", "sun",
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "today", "tonight", "now", "next", "end", "all", "final", "redzone", "audio",
        "english", "arabic", "french", "spanish"
    ]
}

struct ChannelMatchIndex: Sendable {
    private struct GuideEntry: Sendable {
        let start: Date
        let stop: Date
        let tokens: [String]
    }

    private struct IndexedChannel: Sendable {
        let match: MatchChannel
        let label: ChannelLabel
        let labelTokens: [String]
        let carrierTokens: [String]
        let callLetters: Bool
        let labelSports: Set<Sport>
        let categorySports: Set<Sport>
        let countryCode: String?
        let isEnglish: Bool
        let qualityRank: Int
        let multiEventService: Bool
    }

    private let channels: [IndexedChannel]
    private let postings: [String: [Int]]
    private let guidePostings: [String: [Int]]
    private let guideEntries: [[GuideEntry]]

    private static let callLettersRegex = CompiledRegexBox(#"\([WK][A-Za-z]{2,3}(?:-[A-Za-z]{1,2})?\)"#)

    init(channels matchChannels: [MatchChannel], programmes: [Int: [GuideProgramme]], now: Date) {
        var indexed: [IndexedChannel] = []
        indexed.reserveCapacity(matchChannels.count)
        var postingMap: [String: [Int]] = [:]
        postingMap.reserveCapacity(matchChannels.count * 3)
        var guidePostingMap: [String: [Int]] = [:]
        var entriesByChannel: [[GuideEntry]] = []
        entriesByChannel.reserveCapacity(matchChannels.count)
        var categoryTokenCache: [String: [String]] = [:]
        var categorySportCache: [String: Set<Sport>] = [:]

        for (index, match) in matchChannels.enumerated() {
            let channel = match.channel
            let label = ChannelLabelParser.parse(channel.name, labelUpdatedAt: channel.labelUpdatedAt, now: now)
            var labelTokens = MatchText.tokens(channel.name)
            if let guideTitle = match.guideTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !guideTitle.isEmpty {
                labelTokens.append("|")
                labelTokens.append(contentsOf: MatchText.tokens(guideTitle))
            }
            let categoryTokens: [String]
            if let cached = categoryTokenCache[match.categoryName] {
                categoryTokens = cached
            } else {
                let tokens = MatchText.tokens(match.categoryName)
                categoryTokenCache[match.categoryName] = tokens
                categoryTokens = tokens
            }
            var carrierTokens = labelTokens
            carrierTokens.append("|")
            carrierTokens.append(contentsOf: categoryTokens)

            let labelSports = SportsClassifier.sports(
                inTokens: labelTokens.filter { $0 != "@" && $0 != "-" }
            )
            let categorySports: Set<Sport>
            if let cached = categorySportCache[match.categoryName] {
                categorySports = cached
            } else {
                let sports = SportsClassifier.sports(
                    inTokens: categoryTokens.filter { $0 != "@" && $0 != "-" }
                )
                categorySportCache[match.categoryName] = sports
                categorySports = sports
            }
            let country = Self.leadingCountryCode(in: channel.name) ?? Self.leadingCountryCode(in: match.categoryName)
            let english = Self.isEnglish(tokens: carrierTokens, country: country)
            let plusText: String?
            if channel.name.contains("+") || match.categoryName.contains("+") || (match.guideTitle?.contains("+") ?? false) {
                plusText = MatchText.folded("\(channel.name) \(match.categoryName) \(match.guideTitle ?? "")")
            } else {
                plusText = nil
            }
            let multiEvent = Self.isMultiEventService(tokens: carrierTokens, foldedText: plusText)
            let indexedChannel = IndexedChannel(
                match: match,
                label: label,
                labelTokens: labelTokens,
                carrierTokens: carrierTokens,
                callLetters: Self.hasCallLetters(channel.name),
                labelSports: labelSports,
                categorySports: categorySports,
                countryCode: country,
                isEnglish: english,
                qualityRank: Self.qualityRank(tokens: labelTokens),
                multiEventService: multiEvent
            )
            indexed.append(indexedChannel)

            for token in carrierTokens where Self.isIndexable(token) {
                postingMap[token, default: []].append(index)
            }

            var entries: [GuideEntry] = []
            if let programmes = programmes[channel.id] {
                var seenGuideTokens = Set<String>()
                for programme in programmes {
                    let combined = [programme.title, programme.subtitle ?? "", programme.description ?? ""]
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    let tokens = MatchText.tokens(combined)
                    entries.append(GuideEntry(start: programme.start, stop: programme.stop, tokens: tokens))
                    for token in tokens where Self.isIndexable(token) {
                        if seenGuideTokens.insert(token).inserted {
                            guidePostingMap[token, default: []].append(index)
                        }
                    }
                }
            }
            entriesByChannel.append(entries)
        }

        self.channels = indexed
        self.postings = postingMap
        self.guidePostings = guidePostingMap
        self.guideEntries = entriesByChannel
    }

    func feeds(
        for event: SportsEvent,
        among events: [SportsEvent],
        preferredCountries: Set<String>
    ) -> [MatchedFeed] {
        let patterns = event.teams.prefix(2).map(TeamPattern.init(team:))
        guard patterns.count >= 2 else {
            return fallbackFeeds(for: event, among: events, preferredCountries: preferredCountries)
        }
        let preferred = Set(preferredCountries.map { $0.uppercased() })

        var candidates = Set<Int>()
        for pattern in patterns {
            for alias in pattern.aliases where !alias.isEmpty {
                let tokens = alias.filter { Self.isIndexable($0) }
                guard !tokens.isEmpty else { continue }
                var labelCandidates: Set<Int>?
                var guideCandidates: Set<Int>?
                for token in tokens {
                    let labelList = postings[token] ?? []
                    let guideList = guidePostings[token] ?? []
                    if let current = labelCandidates {
                        labelCandidates = current.intersection(labelList)
                    } else {
                        labelCandidates = Set(labelList)
                    }
                    if let current = guideCandidates {
                        guideCandidates = current.intersection(guideList)
                    } else {
                        guideCandidates = Set(guideList)
                    }
                    if (labelCandidates?.isEmpty ?? true) && (guideCandidates?.isEmpty ?? true) { break }
                }
                if let labelCandidates { candidates.formUnion(labelCandidates) }
                if let guideCandidates { candidates.formUnion(guideCandidates) }
            }
            if !pattern.abbreviation.isEmpty {
                if let list = postings[pattern.abbreviation] { candidates.formUnion(list) }
                if let list = guidePostings[pattern.abbreviation] { candidates.formUnion(list) }
            }
        }

        var exclusiveNetworks: [String] = []
        var seenNetworks = Set<String>()
        for broadcast in event.broadcasts {
            let trimmed = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = MatchText.folded(trimmed)
            guard seenNetworks.insert(key).inserted else { continue }
            guard !Self.isMultiEventService(text: trimmed) else { continue }
            if Self.isNetworkExclusive(trimmed, for: event, among: events) {
                exclusiveNetworks.append(trimmed)
                for token in MatchText.tokens(trimmed) {
                    if let list = postings[token] { candidates.formUnion(list) }
                }
            }
        }

        guard !candidates.isEmpty else { return [] }

        var matches: [(feed: MatchedFeed, info: IndexedChannel)] = []
        for index in candidates {
            let info = channels[index]
            let label = info.label
            if label.hasEnded || label.isPlaceholder { continue }
            if !info.labelSports.isEmpty {
                if !info.labelSports.contains(event.sport) { continue }
            } else if !info.categorySports.isEmpty {
                if !info.categorySports.contains(event.sport) { continue }
            }

            let labelHits = MatchText.teamHits(
                patterns: patterns,
                tokens: info.labelTokens,
                skipPrefixShadow: info.callLetters
            )
            let labelHitCount = labelHits.filter { $0 }.count
            let guideHits = guideHits(for: info, index: index, event: event, patterns: patterns)
            let guideHitCount = guideHits.filter { $0 }.count

            if guideHitCount == patterns.count {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 98,
                        reason: "TV guide matches both teams",
                        tier: .confirmed
                    ),
                    info
                ))
                continue
            }

            if !info.callLetters && labelHitCount == patterns.count {
                if label.fits(eventStart: event.start, labelUpdatedAt: info.match.channel.labelUpdatedAt) {
                    matches.append((
                        MatchedFeed(
                            channel: info.match.channel,
                            confidence: 90,
                            reason: "Both teams appear in the provider listing",
                            tier: .confirmed
                        ),
                        info
                    ))
                }
                continue
            }

            if info.callLetters {
                if !info.multiEventService, labelHits.contains(true), let network = networkMatch(for: info, event: event) {
                    matches.append((
                        MatchedFeed(
                            channel: info.match.channel,
                            confidence: 70,
                            reason: "Local station carries \(network) for one of the teams",
                            tier: .likely
                        ),
                        info
                    ))
                    continue
                }
            } else if labelHitCount == 0, let network = networkMatch(for: info, event: event), !info.multiEventService {
                if exclusiveNetworks.contains(where: { MatchText.networkKey($0) == MatchText.networkKey(network) }) {
                    matches.append((
                        MatchedFeed(
                            channel: info.match.channel,
                            confidence: 65,
                            reason: "National channel carries \(network)",
                            tier: .likely
                        ),
                        info
                    ))
                    continue
                }
            }

            if labelHitCount == 1 && label.fits(eventStart: event.start, labelUpdatedAt: info.match.channel.labelUpdatedAt) {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 35,
                        reason: "Other possible feed · only one team appears",
                        tier: .possible
                    ),
                    info
                ))
            } else if labelHitCount == 0 && guideHitCount == 1 {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 35,
                        reason: "Other possible feed · only one team appears",
                        tier: .possible
                    ),
                    info
                ))
            }
        }
        return sorted(matches, preferredCountries: preferred)
    }

    private func guideHits(
        for info: IndexedChannel,
        index: Int,
        event: SportsEvent,
        patterns: [TeamPattern]
    ) -> [Bool] {
        let entries = guideEntries[index]
        guard !entries.isEmpty else { return [Bool](repeating: false, count: patterns.count) }
        let windowStart = event.start.addingTimeInterval(-30 * 60)
        let windowEnd = event.start.addingTimeInterval(3 * 3600)
        var combined: [String] = []
        for entry in entries where entry.stop >= windowStart && entry.start <= windowEnd {
            if !combined.isEmpty { combined.append("|") }
            combined.append(contentsOf: entry.tokens)
        }
        guard !combined.isEmpty else { return [Bool](repeating: false, count: patterns.count) }
        return MatchText.teamHits(patterns: patterns, tokens: combined, skipPrefixShadow: false)
    }

    private func networkMatch(for info: IndexedChannel, event: SportsEvent) -> String? {
        for broadcast in event.broadcasts {
            let trimmed = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !Self.isMultiEventService(text: trimmed) else { continue }
            let tokens = MatchText.tokens(trimmed)
            if MatchText.containsPhrase(tokens, in: info.carrierTokens) {
                return trimmed
            }
        }
        return nil
    }

    private func fallbackFeeds(
        for event: SportsEvent,
        among events: [SportsEvent],
        preferredCountries: Set<String>
    ) -> [MatchedFeed] {
        let words = Array(Set(MatchText.tokens(event.title).filter {
            $0.count > 3 && !Self.genericEventWords.contains($0)
        }))
        guard !words.isEmpty else { return [] }
        let required = min(2, words.count)
        let preferred = Set(preferredCountries.map { $0.uppercased() })
        var candidates = Set<Int>()
        for word in words {
            if let list = postings[word] { candidates.formUnion(list) }
        }
        var matches: [(feed: MatchedFeed, info: IndexedChannel)] = []
        for index in candidates {
            let info = channels[index]
            let label = info.label
            if label.hasEnded || label.isPlaceholder { continue }
            if !info.labelSports.isEmpty {
                if !info.labelSports.contains(event.sport) { continue }
            } else if !info.categorySports.isEmpty {
                if !info.categorySports.contains(event.sport) { continue }
            }
            let labelSet = Set(info.labelTokens)
            let labelHits = words.filter { labelSet.contains($0) }.count
            let windowStart = event.start.addingTimeInterval(-30 * 60)
            let windowEnd = event.start.addingTimeInterval(3 * 3600)
            var guideTokens = Set<String>()
            for entry in guideEntries[index] where entry.stop >= windowStart && entry.start <= windowEnd {
                guideTokens.formUnion(entry.tokens)
            }
            let guideHits = words.filter { guideTokens.contains($0) }.count
            if guideHits >= required {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 95,
                        reason: "TV guide matches this event",
                        tier: .confirmed
                    ),
                    info
                ))
            } else if labelHits >= required, label.fits(eventStart: event.start, labelUpdatedAt: info.match.channel.labelUpdatedAt) {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 80,
                        reason: "Event-specific words appear in the provider listing",
                        tier: .confirmed
                    ),
                    info
                ))
            } else if labelHits == 1, label.fits(eventStart: event.start, labelUpdatedAt: info.match.channel.labelUpdatedAt) {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 35,
                        reason: "Other possible feed · only one event word appears",
                        tier: .possible
                    ),
                    info
                ))
            }
        }
        return sorted(matches, preferredCountries: preferred)
    }

    private func sorted(
        _ matches: [(feed: MatchedFeed, info: IndexedChannel)],
        preferredCountries: Set<String>
    ) -> [MatchedFeed] {
        matches.sorted { left, right in
            if left.feed.tier != right.feed.tier { return left.feed.tier > right.feed.tier }
            let leftCountry = left.info.countryCode?.uppercased()
            let rightCountry = right.info.countryCode?.uppercased()
            let leftPreferred = leftCountry.map { preferredCountries.contains($0) } ?? false
            let rightPreferred = rightCountry.map { preferredCountries.contains($0) } ?? false
            if leftPreferred != rightPreferred { return leftPreferred && !rightPreferred }
            let leftUS = leftCountry == "US"
            let rightUS = rightCountry == "US"
            if leftUS != rightUS { return leftUS && !rightUS }
            if left.info.isEnglish != right.info.isEnglish { return left.info.isEnglish && !right.info.isEnglish }
            if left.info.qualityRank != right.info.qualityRank { return left.info.qualityRank < right.info.qualityRank }
            let leftName = MatchText.sortName(left.feed.channel.name)
            let rightName = MatchText.sortName(right.feed.channel.name)
            if leftName != rightName { return leftName < rightName }
            return left.feed.channel.id < right.feed.channel.id
        }.map(\.feed)
    }

    private static let genericEventWords: Set<String> = ["grand", "prix", "race", "racing", "formula"]

    private static func isIndexable(_ token: String) -> Bool {
        token != "|" && token != "@" && token != "-" && token != "vs" && token != "v" && token != "at"
    }

    private static func hasCallLetters(_ text: String) -> Bool {
        guard text.contains("(W") || text.contains("(K") || text.contains("(w") || text.contains("(k") else {
            return false
        }
        return callLettersRegex.matches(text)
    }

    private static func isNetworkExclusive(_ network: String, for event: SportsEvent, among events: [SportsEvent]) -> Bool {
        let key = MatchText.networkKey(network)
        for other in events where other.id != event.id {
            guard other.league.caseInsensitiveCompare(event.league) == .orderedSame else { continue }
            guard abs(other.start.timeIntervalSince(event.start)) <= 3 * 3600 else { continue }
            if other.broadcasts.contains(where: { MatchText.networkKey($0) == key }) { return false }
        }
        return true
    }

    private static let validCountryCodes: Set<String> = [
        "US", "UK", "GB", "CA", "AU", "NZ", "IE", "FR", "DE", "ES", "IT", "MX", "AR", "BR",
        "SE", "NO", "FI", "DK", "NL", "SW", "SN", "TW", "CH", "AT", "BE", "PT", "PL", "RU",
        "UA", "CZ", "SK", "HU", "RO", "BG", "HR", "SI", "RS", "BA", "MK", "AL", "EE", "LV",
        "LT", "IS", "LU", "MT", "CY", "GR", "TR", "IL", "SA", "AE", "EG", "MA", "QA", "KW",
        "BH", "OM", "JO", "LB", "IQ", "IR", "PK", "BD", "LK", "NP", "IN", "CN", "HK", "MO",
        "JP", "KR", "TW", "SG", "MY", "ID", "PH", "TH", "VN", "KH", "LA", "MM", "MN", "KZ",
        "UZ", "GE", "AM", "AZ", "BY", "MD", "ZA", "NG", "KE", "GH", "CO", "CL", "PE", "VE",
        "EC", "UY", "PY", "BO", "CR", "PA", "GT", "HN", "SV", "NI", "DO", "PR", "JM", "TT",
        "BS", "BB", "CU", "HT", "FJ", "PG"
    ]

    private static func leadingCountryCode(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        let characters = Array(trimmed.prefix(5))
        if characters[0] == "|" {
            guard characters.count >= 4 else { return nil }
            if characters[1].isLetter, characters[2].isLetter, characters[3] == "|" {
                let code = String([characters[1], characters[2]]).uppercased()
                return validCountryCodes.contains(code) ? code : nil
            }
            return nil
        }
        guard characters[0].isLetter, characters[1].isLetter else { return nil }
        let code = String(characters[0...1]).uppercased()
        if characters.count == 2 { return validCountryCodes.contains(code) ? code : nil }
        let third = characters[2]
        if third == "-" || third == "|" || third == ":" || third == " " || third == "\t" {
            return validCountryCodes.contains(code) ? code : nil
        }
        return nil
    }

    private static let englishCountryCodes: Set<String> = ["US", "UK", "GB", "CA", "AU", "NZ", "IE"]

    private static let nonEnglishTokenMarkers: Set<String> = [
        "arabic", "عربي", "french", "francais", "spanish", "espanol", "castellano",
        "german", "deutsch", "italian", "italiano", "portuguese", "portugues",
        "norsk", "svenska", "suomi", "dansk", "turkish", "turkce", "dutch", "nederlands",
        "polish", "russian", "hindi", "urdu", "tamil", "telugu", "japanese", "korean",
        "chinese", "mandarin", "cantonese", "vietnamese", "thai", "indonesian", "malay",
        "greek", "hebrew", "persian", "farsi"
    ]

    private static func isEnglish(tokens: [String], country: String?) -> Bool {
        if tokens.contains("english") { return true }
        for token in tokens where nonEnglishTokenMarkers.contains(token) { return false }
        if let country { return englishCountryCodes.contains(country) }
        return true
    }

    private static func qualityRank(tokens: [String]) -> Int {
        var rank = 3
        for token in tokens {
            if token == "4k" || token == "uhd" { return 0 }
            if token == "fhd" || token == "1080" { rank = min(rank, 1) }
            else if token == "hd" || token == "720" { rank = min(rank, 2) }
        }
        return rank
    }

    private static let multiEventSingleTokens: Set<String> = [
        "prime", "peacock", "flosports", "flo", "dazn", "fubo", "fubotv", "viaplay"
    ]

    private static let multiEventPhrases: [[String]] = [
        ["league", "pass"], ["game", "pass"], ["prime", "video"], ["amazon", "prime"],
        ["paramount", "plus"], ["flo", "sports"], ["apple", "tv"], ["fox", "one"]
    ]

    private static func isMultiEventService(text: String) -> Bool {
        let folded = MatchText.folded(text)
        let tokens = MatchText.tokens(text)
        return isMultiEventService(tokens: tokens, foldedText: folded)
    }

    private static func isMultiEventService(tokens: [String], foldedText folded: String?) -> Bool {
        if let folded, folded.contains("espn+") || folded.contains("espn plus")
            || folded.contains("paramount+") || folded.contains("discovery+") {
            return true
        }
        for token in tokens where multiEventSingleTokens.contains(token) { return true }
        for phrase in multiEventPhrases where MatchText.containsPhrase(phrase, in: tokens) {
            return true
        }
        return false
    }
}

private extension MatchText {
    static func networkKey(_ text: String) -> String {
        folded(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func sortName(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
