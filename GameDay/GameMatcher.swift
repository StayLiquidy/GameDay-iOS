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

private struct TeamAlias: Hashable, Sendable {
    let tokens: [String]
    let requiresFollowerCheck: Bool
}

private struct TeamPattern: Sendable {
    let aliases: [TeamAlias]
    let abbreviation: String
    let isCollege: Bool
    let hasCollegeInName: Bool
    let hasUniversityInName: Bool

    init(team: SportsTeam, isCollege: Bool = false) {
        let full = MatchText.tokens(team.name)
        let short = MatchText.tokens(team.shortName)
        let abbreviationTokens = MatchText.tokens(team.abbreviation)
        let abbreviation = abbreviationTokens.first ?? ""
        let location = MatchText.tokens(team.location ?? "")
        let nameTokens = full + short + location
        self.isCollege = isCollege
        self.hasCollegeInName = nameTokens.contains("college")
        self.hasUniversityInName = nameTokens.contains("university")

        var values = Set<TeamAlias>()
        if !full.isEmpty {
            values.insert(TeamAlias(tokens: full, requiresFollowerCheck: false))
        }
        let shortIsLeadingPart = !short.isEmpty && full.count > short.count && Array(full.prefix(short.count)) == short
        if !short.isEmpty {
            values.insert(TeamAlias(tokens: short, requiresFollowerCheck: shortIsLeadingPart))
        }
        if isCollege, !location.isEmpty {
            values.insert(TeamAlias(tokens: location, requiresFollowerCheck: true))
        }
        if short.isEmpty, let last = full.last, full.count > 1 {
            values.insert(TeamAlias(tokens: [last], requiresFollowerCheck: false))
        }
        let combined = MatchText.tokens("\(team.name) \(team.shortName)")
        for (key, aliases) in TeamPattern.nicknameAliases {
            let keyTokens = MatchText.tokens(key)
            if MatchText.containsPhrase(keyTokens, in: full) || MatchText.containsPhrase(keyTokens, in: combined) {
                for alias in aliases {
                    let tokens = MatchText.tokens(alias)
                    if !tokens.isEmpty {
                        values.insert(TeamAlias(tokens: tokens, requiresFollowerCheck: false))
                    }
                }
            }
        }
        if !abbreviation.isEmpty {
            let abbreviationAlias = [abbreviation]
            if short != abbreviationAlias || short.isEmpty {
                values = values.filter { $0.tokens != abbreviationAlias }
            }
        }
        self.aliases = values.filter { !$0.tokens.isEmpty }
        self.abbreviation = abbreviation
    }

    func allowsSchoolFollower(_ follower: String) -> Bool {
        guard isCollege else { return false }
        if follower == "college" {
            return !hasUniversityInName || hasCollegeInName
        }
        if follower == "university" {
            return !hasCollegeInName || hasUniversityInName
        }
        return false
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
        alias: TeamAlias,
        owner: Int,
        patterns: [TeamPattern],
        tokens: [String],
        skipShadow: Bool
    ) -> Bool {
        let aliasTokens = alias.tokens
        guard !aliasTokens.isEmpty, tokens.count >= aliasTokens.count else { return false }
        let limit = tokens.count - aliasTokens.count
        var start = 0
        while start <= limit {
            if matches(aliasTokens, at: start, in: tokens) {
                let checkFollowers = !skipShadow && alias.requiresFollowerCheck
                if occurrenceIsValid(
                    alias: alias,
                    owner: owner,
                    at: start,
                    patterns: patterns,
                    tokens: tokens,
                    checkFollowers: checkFollowers
                ) {
                    return true
                }
            }
            start += 1
        }
        return false
    }

    private static let leadingQualifiers: Set<String> = [
        "north", "south", "east", "west",
        "northern", "southern", "eastern", "western",
        "central", "new", "old", "upper", "lower", "mid", "middle",
        "greater", "great", "metro", "inner", "outer", "upstate", "downstate",
        "northwest", "northeast", "southwest", "southeast",
        "northwestern", "northeastern", "southwestern", "southeastern"
    ]

    private static func occurrenceIsValid(
        alias: TeamAlias,
        owner: Int,
        at start: Int,
        patterns: [TeamPattern],
        tokens: [String],
        checkFollowers: Bool
    ) -> Bool {
        let aliasTokens = alias.tokens
        if start > 0 {
            let previous = tokens[start - 1]
            if leadingQualifiers.contains(previous) {
                var coveredByOwnAlias = false
                for longer in patterns[owner].aliases where longer.tokens.count >= aliasTokens.count + 1 {
                    let maxOffset = longer.tokens.count - aliasTokens.count
                    if maxOffset >= 1 {
                        for offset in 1...maxOffset where longer.tokens[offset - 1] == previous {
                            if Array(longer.tokens[offset..<(offset + aliasTokens.count)]) == aliasTokens,
                               matches(longer.tokens, at: start - offset, in: tokens) {
                                coveredByOwnAlias = true
                                break
                            }
                        }
                    }
                    if coveredByOwnAlias { break }
                }
                if !coveredByOwnAlias { return false }
            }
        }
        guard checkFollowers else { return true }
        for longer in patterns[owner].aliases where longer.tokens.count > aliasTokens.count && longer.tokens.starts(with: aliasTokens) {
            if matches(longer.tokens, at: start, in: tokens) { return true }
        }
        let end = start + aliasTokens.count
        guard end < tokens.count else { return true }
        let next = tokens[end]
        if allowedFollowers.contains(next) { return true }
        if patterns[owner].allowsSchoolFollower(next) { return true }
        if next.contains(where: { $0.isNumber }) { return true }
        for pattern in patterns {
            for otherAlias in pattern.aliases where otherAlias.tokens.first == next {
                if matches(otherAlias.tokens, at: end, in: tokens) { return true }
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
        "sd", "hevc", "raw", "backup", "feed", "home", "away", "week",
        "tnt", "tbs", "trutv", "cbssn", "btn", "sec", "acc", "peacock", "prime", "dazn", "max", "disney",
        "am", "pm", "et", "est", "edt", "ct", "cst", "pt", "pst", "mt", "mst", "gmt", "utc",
        "uk", "us", "ca", "usa", "canada",
        "mon", "tue", "wed", "thu", "fri", "sat", "sun",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        "january", "february", "march", "april", "june", "july", "august",
        "september", "october", "november", "december",
        "today", "tonight", "now", "next", "end", "all", "final", "redzone", "audio",
        "english", "arabic", "french", "spanish"
    ]
}

struct ChannelMatchIndex: Sendable {
    private struct NetworkSpec: Sendable {
        let broadcast: String
        let canonical: String
        let patterns: [[String]]
        let allowsStationNumber: Bool
    }

    private struct GuideEntry: Sendable {
        let start: Date
        let stop: Date
        let tokens: [String]
    }

    private struct IndexedChannel: Sendable {
        let match: MatchChannel
        let label: ChannelLabel
        let nameTokens: [String]
        let labelTokens: [String]
        let categoryTokens: [String]
        let carrierTokens: [String]
        let callLetters: Bool
        let isLocalAffiliate: Bool
        let labelSports: Set<Sport>
        let categorySports: Set<Sport>
        let countryCode: String?
        let isEnglish: Bool
        let qualityRank: Int
        let multiEventService: Bool
        let isWomenLabel: Bool
        let isAlternateView: Bool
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
            let nameTokens = MatchText.tokens(channel.name)
            var labelTokens = nameTokens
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
            let callLetters = Self.hasCallLetters(channel.name)
            let isWomen = Self.isWomenLabel(
                rawName: channel.name,
                guideTitle: match.guideTitle,
                tokens: labelTokens,
                slot: label.slot,
                date: label.date
            )
            let isAlternate = Self.isAlternateView(tokens: labelTokens)
            let indexedChannel = IndexedChannel(
                match: match,
                label: label,
                nameTokens: nameTokens,
                labelTokens: labelTokens,
                categoryTokens: categoryTokens,
                carrierTokens: carrierTokens,
                callLetters: callLetters,
                isLocalAffiliate: Self.isLocalAffiliate(
                    channelName: channel.name,
                    nameTokens: nameTokens,
                    callLetters: callLetters
                ),
                labelSports: labelSports,
                categorySports: categorySports,
                countryCode: country,
                isEnglish: english,
                qualityRank: Self.qualityRank(tokens: labelTokens),
                multiEventService: multiEvent,
                isWomenLabel: isWomen,
                isAlternateView: isAlternate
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
                    if Self.isWomenGuide(raw: combined, tokens: tokens) { continue }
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
        let preferred = Set(preferredCountries.map { $0.uppercased() })
        if event.sport == .ufc {
            return ufcFeeds(for: event, preferredCountries: preferred)
        }
        let isCollege = event.sport == .ncaaf || event.sport == .ncaab
        let patterns = event.teams.prefix(2).map { TeamPattern(team: $0, isCollege: isCollege) }
        guard patterns.count >= 2 else {
            return fallbackFeeds(for: event, among: events, preferredCountries: preferredCountries)
        }

        var candidates = Set<Int>()
        for pattern in patterns {
            for alias in pattern.aliases where !alias.tokens.isEmpty {
                let tokens = alias.tokens.filter { Self.isIndexable($0) }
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
                if let spec = Self.networkSpec(for: trimmed) {
                    for pattern in spec.patterns {
                        for token in pattern {
                            if let list = postings[token] { candidates.formUnion(list) }
                        }
                    }
                }
            }
        }

        guard !candidates.isEmpty else { return [] }

        var matches: [(feed: MatchedFeed, info: IndexedChannel)] = []
        var networkLocalAffiliateIDs = Set<Int>()
        for index in candidates {
            let info = channels[index]
            let label = info.label
            if label.hasEnded || label.isPlaceholder || info.isWomenLabel { continue }
            if !Self.sportsCompatible(sports: info.labelSports, tokens: info.labelTokens, eventSport: event.sport) {
                continue
            }
            if info.labelSports.isEmpty,
               !Self.sportsCompatible(sports: info.categorySports, tokens: info.categoryTokens, eventSport: event.sport) {
                continue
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
            }
            if labelHitCount == 0, !info.multiEventService,
               let network = networkEvidenceMatch(for: info, event: event, preferredCountries: preferred) {
                if exclusiveNetworks.contains(where: { MatchText.networkKey($0) == MatchText.networkKey(network) }) {
                    let local = info.isLocalAffiliate
                    matches.append((
                        MatchedFeed(
                            channel: info.match.channel,
                            confidence: local ? 60 : 65,
                            reason: local ? "Local affiliate carries \(network)" : "National channel carries \(network)",
                            tier: .likely
                        ),
                        info
                    ))
                    if local {
                        networkLocalAffiliateIDs.insert(info.match.channel.id)
                    }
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
        let sortedFeeds = sorted(
            matches,
            preferredCountries: preferred,
            listedNetworkSpecs: Self.listedNetworkSpecs(for: event.broadcasts)
        )
        guard !networkLocalAffiliateIDs.isEmpty else { return sortedFeeds }
        var keptLocal = 0
        return sortedFeeds.filter { feed in
            guard networkLocalAffiliateIDs.contains(feed.channel.id) else { return true }
            guard keptLocal < 10 else { return false }
            keptLocal += 1
            return true
        }
    }

    private struct UFCCardInfo: Sendable {
        let number: Int?
        let headliners: [[String]]
    }

    private static func ufcCardInfo(from title: String) -> UFCCardInfo {
        let tokens = MatchText.tokens(title)
        var number: Int?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            if token == "ufc" {
                if index + 1 < tokens.count, isNumberToken(tokens[index + 1]), let value = Int(tokens[index + 1]) {
                    number = value
                    break
                }
            } else if token.hasPrefix("ufc") {
                let rest = token.dropFirst(3)
                if !rest.isEmpty, rest.allSatisfy({ $0.isNumber }), let value = Int(rest) {
                    number = value
                    break
                }
            }
            index += 1
        }

        var headliners: [[String]] = []
        if let colonIndex = title.firstIndex(of: ":") {
            let remainder = String(title[title.index(after: colonIndex)...])
            let parts = MatchText.tokens(remainder)
            if let separator = parts.firstIndex(where: { $0 == "vs" || $0 == "v" || $0 == "at" || $0 == "@" }) {
                let left = Array(parts[..<separator])
                let right = Array(parts[(separator + 1)...])
                if !left.isEmpty, !right.isEmpty {
                    headliners = [left, right]
                }
            }
        }
        return UFCCardInfo(number: number, headliners: headliners)
    }

    private static func namesUFC(_ tokens: [String]) -> Bool {
        for token in tokens {
            if token == "ufc" { return true }
            if token.hasPrefix("ufc") {
                let rest = token.dropFirst(3)
                if !rest.isEmpty, rest.allSatisfy({ $0.isNumber }) { return true }
            }
        }
        return false
    }

    private static func namesCard(_ tokens: [String], number: Int?) -> Bool {
        guard let number else { return false }
        for index in tokens.indices {
            let token = tokens[index]
            if token == "ufc", index + 1 < tokens.count, isNumberToken(tokens[index + 1]), Int(tokens[index + 1]) == number {
                return true
            }
            if token.hasPrefix("ufc") {
                let rest = token.dropFirst(3)
                if !rest.isEmpty, rest.allSatisfy({ $0.isNumber }), Int(rest) == number {
                    return true
                }
            }
        }
        return false
    }

    private static func namesBothHeadliners(_ tokens: [String], headliners: [[String]]) -> Bool {
        guard headliners.count == 2 else { return false }
        return headliners.allSatisfy { MatchText.containsPhrase($0, in: tokens) }
    }

    private func unionPostings(for token: String) -> Set<Int> {
        var result = Set(postings[token] ?? [])
        result.formUnion(guidePostings[token] ?? [])
        return result
    }

    private func ufcFeeds(for event: SportsEvent, preferredCountries preferred: Set<String>) -> [MatchedFeed] {
        let card = Self.ufcCardInfo(from: event.title)
        guard card.number != nil || card.headliners.count == 2 else { return [] }

        var ufcCandidates = unionPostings(for: "ufc")
        var evidenceCandidates = Set<Int>()
        if let number = card.number {
            let combined = "ufc\(number)"
            ufcCandidates.formUnion(unionPostings(for: combined))
            evidenceCandidates.formUnion(unionPostings(for: String(number)))
            evidenceCandidates.formUnion(unionPostings(for: combined))
        }
        if card.headliners.count == 2 {
            var both: Set<Int>?
            for name in card.headliners {
                for token in name where Self.isIndexable(token) {
                    let set = unionPostings(for: token)
                    if let current = both {
                        both = current.intersection(set)
                    } else {
                        both = set
                    }
                }
            }
            if let both { evidenceCandidates.formUnion(both) }
        }
        let candidates = ufcCandidates.intersection(evidenceCandidates)
        guard !candidates.isEmpty else { return [] }

        let windowStart = event.start.addingTimeInterval(-30 * 60)
        let windowEnd = event.start.addingTimeInterval(3 * 3600)
        var matches: [(feed: MatchedFeed, info: IndexedChannel)] = []
        for index in candidates {
            let info = channels[index]
            let label = info.label
            if label.hasEnded || label.isPlaceholder || info.isWomenLabel { continue }
            if !Self.sportsCompatible(sports: info.labelSports, tokens: info.labelTokens, eventSport: event.sport) {
                continue
            }
            if info.labelSports.isEmpty,
               !Self.sportsCompatible(sports: info.categorySports, tokens: info.categoryTokens, eventSport: event.sport) {
                continue
            }

            var guideConfirmed = false
            for entry in guideEntries[index] where entry.stop >= windowStart && entry.start <= windowEnd {
                let matchesCardNumber = Self.namesCard(entry.tokens, number: card.number)
                let matchesHeadliners = Self.namesBothHeadliners(entry.tokens, headliners: card.headliners)
                if Self.namesUFC(entry.tokens), matchesCardNumber || matchesHeadliners {
                    guideConfirmed = true
                    break
                }
            }
            if guideConfirmed {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 98,
                        reason: "TV guide matches this event",
                        tier: .confirmed
                    ),
                    info
                ))
                continue
            }

            let labelMatchesCardNumber = Self.namesCard(info.labelTokens, number: card.number)
            let labelMatchesHeadliners = Self.namesBothHeadliners(info.labelTokens, headliners: card.headliners)
            let labelIsEvidence = Self.namesUFC(info.labelTokens) && (labelMatchesCardNumber || labelMatchesHeadliners)
            if labelIsEvidence, label.fits(eventStart: event.start, labelUpdatedAt: info.match.channel.labelUpdatedAt) {
                matches.append((
                    MatchedFeed(
                        channel: info.match.channel,
                        confidence: 90,
                        reason: "UFC card appears in the provider listing",
                        tier: .confirmed
                    ),
                    info
                ))
            }
        }
        return sorted(
            matches,
            preferredCountries: preferred,
            listedNetworkSpecs: Self.listedNetworkSpecs(for: event.broadcasts)
        )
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
            guard let spec = Self.networkSpec(for: trimmed) else { continue }
            if Self.containsNetwork(spec: spec, in: info.nameTokens) {
                return trimmed
            }
        }
        return nil
    }

    private func networkEvidenceMatch(
        for info: IndexedChannel,
        event: SportsEvent,
        preferredCountries: Set<String>
    ) -> String? {
        if info.label.slot != nil && info.label.eventText != nil { return nil }
        if info.label.date != nil { return nil }
        if info.nameTokens.contains(where: { Self.versusSeparators.contains($0) }) { return nil }
        if let country = info.countryCode, !preferredCountries.contains(country.uppercased()) { return nil }
        return networkMatch(for: info, event: event)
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
            if label.hasEnded || label.isPlaceholder || info.isWomenLabel { continue }
            if !Self.sportsCompatible(sports: info.labelSports, tokens: info.labelTokens, eventSport: event.sport) {
                continue
            }
            if info.labelSports.isEmpty,
               !Self.sportsCompatible(sports: info.categorySports, tokens: info.categoryTokens, eventSport: event.sport) {
                continue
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
        return sorted(
            matches,
            preferredCountries: preferred,
            listedNetworkSpecs: Self.listedNetworkSpecs(for: event.broadcasts)
        )
    }

    private func sorted(
        _ matches: [(feed: MatchedFeed, info: IndexedChannel)],
        preferredCountries: Set<String>,
        listedNetworkSpecs: [NetworkSpec]
    ) -> [MatchedFeed] {
        var listedNetworkChannelIDs = Set<Int>()
        if !listedNetworkSpecs.isEmpty {
            for entry in matches where listedNetworkSpecs.contains(where: {
                Self.containsNetwork(spec: $0, in: entry.info.nameTokens)
            }) {
                listedNetworkChannelIDs.insert(entry.feed.channel.id)
            }
        }
        return matches.sorted { left, right in
            if left.feed.tier != right.feed.tier { return left.feed.tier > right.feed.tier }
            if left.info.isAlternateView != right.info.isAlternateView {
                return !left.info.isAlternateView
            }
            let leftCountry = left.info.countryCode?.uppercased()
            let rightCountry = right.info.countryCode?.uppercased()
            let leftPreferred = leftCountry.map { preferredCountries.contains($0) } ?? false
            let rightPreferred = rightCountry.map { preferredCountries.contains($0) } ?? false
            if leftPreferred != rightPreferred { return leftPreferred && !rightPreferred }
            let leftUS = leftCountry == "US"
            let rightUS = rightCountry == "US"
            if leftUS != rightUS { return leftUS && !rightUS }
            if left.info.isEnglish != right.info.isEnglish { return left.info.isEnglish && !right.info.isEnglish }
            let leftListed = listedNetworkChannelIDs.contains(left.feed.channel.id)
            let rightListed = listedNetworkChannelIDs.contains(right.feed.channel.id)
            if leftListed != rightListed { return leftListed && !rightListed }
            if left.info.isLocalAffiliate != right.info.isLocalAffiliate { return !left.info.isLocalAffiliate }
            if left.info.qualityRank != right.info.qualityRank { return left.info.qualityRank < right.info.qualityRank }
            let leftName = MatchText.sortName(left.feed.channel.name)
            let rightName = MatchText.sortName(right.feed.channel.name)
            if leftName != rightName { return leftName < rightName }
            return left.feed.channel.id < right.feed.channel.id
        }.map(\.feed)
    }

    private static let genericEventWords: Set<String> = ["grand", "prix", "race", "racing", "formula"]

    private static let alternateViewPhrases: [[String]] = [
        ["action", "cam"],
        ["action", "cams"],
        ["performance", "view"],
        ["rail", "cam"],
        ["star", "cam"],
        ["coaches", "film"],
        ["all", "22"],
        ["manningcast"],
        ["alt", "cast"],
        ["altcast"]
    ]

    private static func isAlternateView(tokens: [String]) -> Bool {
        alternateViewPhrases.contains { MatchText.containsPhrase($0, in: tokens) }
    }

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
            if token == "4k" || token == "uhd" || token == "2160p" { return 0 }
            if token == "fhd" || token == "1080" || token == "1080p" { rank = min(rank, 1) }
            else if token == "hd" || token == "720" || token == "720p" { rank = min(rank, 2) }
        }
        return rank
    }

    private static let versusSeparators: Set<String> = ["@", "-", "vs", "v", "at"]

    private static let explicitSoccerTokens: Set<String> = ["soccer", "mls", "bundesliga"]

    private static let explicitSoccerPhrases: [[String]] = [
        ["premier", "league"], ["la", "liga"], ["champions", "league"], ["serie", "a"], ["ligue", "1"]
    ]

    private static let ambiguousFootballSports: Set<Sport> = [.nfl, .ncaaf, .soccer]

    private static let ambiguousBasketballSports: Set<Sport> = [.nba, .ncaab]

    private static let explicitBasketballTokens: Set<String> = ["nba"]

    private static func sportsCompatible(sports: Set<Sport>, tokens: [String], eventSport: Sport) -> Bool {
        if sports.isEmpty { return true }
        if sports.contains(eventSport) { return true }
        if sports == [.soccer],
           ambiguousFootballSports.contains(eventSport),
           tokens.contains("football") {
            if tokens.contains(where: { explicitSoccerTokens.contains($0) }) { return false }
            if explicitSoccerPhrases.contains(where: { MatchText.containsPhrase($0, in: tokens) }) { return false }
            return true
        }
        if sports == [.nba],
           ambiguousBasketballSports.contains(eventSport),
           tokens.contains("basketball") {
            if tokens.contains(where: { explicitBasketballTokens.contains($0) }) { return false }
            return true
        }
        return false
    }

    private static let womenTokenMarkers: Set<String> = ["ncaaw", "wnba", "wbb", "women", "womens"]

    private static let parenWRegex = CompiledRegexBox(#"\(\s*[Ww]\s*\)"#)

    private static func isWomenLabel(
        rawName: String,
        guideTitle: String?,
        tokens: [String],
        slot: ChannelSlot?,
        date: LabelDate?
    ) -> Bool {
        let hasEventContext = slot != nil
            || date != nil
            || tokens.contains(where: { versusSeparators.contains($0) })
        let raw = guideTitle.map { "\(rawName) \($0)" } ?? rawName
        return isWomenMarker(tokens: tokens, raw: raw, slot: slot, eventContext: hasEventContext)
    }

    private static func isWomenGuide(raw: String, tokens: [String]) -> Bool {
        // Guide programmes are event listings, so a (W) marker always counts.
        isWomenMarker(tokens: tokens, raw: raw, slot: nil, eventContext: true)
    }

    private static func isWomenMarker(
        tokens: [String],
        raw: String,
        slot: ChannelSlot?,
        eventContext: Bool
    ) -> Bool {
        if tokens.contains(where: { womenTokenMarkers.contains($0) }) { return true }
        if let slot {
            let series = MatchText.folded(slot.series).trimmingCharacters(in: .whitespacesAndNewlines)
            if series.hasSuffix(" w") { return true }
        }
        if eventContext, raw.contains("("), raw.contains("W") || raw.contains("w"), parenWRegex.matches(raw) {
            return true
        }
        return false
    }

    private static let callSignRegex = CompiledRegexBox(#"\b[WK][A-Z]{2,3}\b"#)

    private static let majorStationNumberNetworks: Set<String> = ["abc", "cbs", "nbc", "fox", "cw"]

    private static let nonCityBracketMarkers: Set<String> = [
        "sling", "fubo", "peacock", "prime", "prime video", "dazn", "hulu", "youtube",
        "youtube tv", "directv", "dish", "xfinity", "spectrum", "optimum", "verizon",
        "event only", "event", "ppv", "live", "hd", "fhd", "uhd", "4k", "sd", "raw",
        "backup", "feed", "home", "away", "alt", "only", "multi", "multiscreen",
        "stable", "vip", "test", "promo", "sample", "streaming", "stream", "online",
        "web", "app", "mobile", "sports", "espn", "abc", "cbs", "nbc", "fox",
        "game pass", "league pass"
    ]

    private static func bracketContents(in text: String) -> [String] {
        var results: [String] = []
        var current = ""
        var inside = false
        for character in text {
            if character == "[" {
                inside = true
                current.removeAll(keepingCapacity: true)
            } else if character == "]" {
                if inside {
                    results.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                    inside = false
                }
            } else if inside {
                current.append(character)
            }
        }
        return results
    }

    private static func isLocalAffiliate(channelName: String, nameTokens: [String], callLetters: Bool) -> Bool {
        if callLetters { return true }
        if channelName.contains("["), channelName.contains("]") {
            for bracket in bracketContents(in: channelName) {
                let folded = MatchText.folded(bracket).trimmingCharacters(in: .whitespacesAndNewlines)
                if !folded.isEmpty, !nonCityBracketMarkers.contains(folded) {
                    return true
                }
            }
        }
        if channelName.contains("W") || channelName.contains("K"), callSignRegex.matches(channelName) {
            return true
        }
        for index in nameTokens.indices where majorStationNumberNetworks.contains(nameTokens[index]) {
            if index + 1 < nameTokens.count, isNumberToken(nameTokens[index + 1]) {
                return true
            }
        }
        return false
    }

    private static func isNumberToken(_ token: String) -> Bool {
        !token.isEmpty && token.allSatisfy { $0.isNumber }
    }

    private static let siblingNetworkFollowers: Set<String> = [
        "news", "deportes", "sports", "sport", "radio", "business", "weather", "classic", "ocho",
        "u", "college", "acc", "sec"
    ]

    private static func networkSpec(for broadcast: String) -> NetworkSpec? {
        let trimmed = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = MatchText.tokens(trimmed)
        guard !tokens.isEmpty else { return nil }
        let key = tokens.joined(separator: " ")
        switch key {
        case "fs1", "fox sports 1":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "fs1",
                patterns: [["fs1"], ["fox", "sports", "1"]],
                allowsStationNumber: false
            )
        case "fs2", "fox sports 2":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "fs2",
                patterns: [["fs2"], ["fox", "sports", "2"]],
                allowsStationNumber: false
            )
        case "cbssn", "cbs sports network":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "cbssn",
                patterns: [["cbssn"], ["cbs", "sports", "network"]],
                allowsStationNumber: false
            )
        case "btn", "big ten network":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "btn",
                patterns: [["btn"], ["big", "ten", "network"]],
                allowsStationNumber: false
            )
        case "sec", "sec network":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "sec",
                patterns: [["sec"], ["sec", "network"]],
                allowsStationNumber: false
            )
        case "acc", "acc network":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "acc",
                patterns: [["acc"], ["acc", "network"]],
                allowsStationNumber: false
            )
        case "espn2", "espn 2":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "espn2",
                patterns: [["espn2"], ["espn", "2"]],
                allowsStationNumber: false
            )
        case "espnu", "espn u":
            return NetworkSpec(
                broadcast: trimmed,
                canonical: "espnu",
                patterns: [["espnu"], ["espn", "u"]],
                allowsStationNumber: false
            )
        default:
            let canonical = key
            return NetworkSpec(
                broadcast: trimmed,
                canonical: canonical,
                patterns: [tokens],
                allowsStationNumber: majorStationNumberNetworks.contains(canonical)
            )
        }
    }

    private static func listedNetworkSpecs(for broadcasts: [String]) -> [NetworkSpec] {
        var specs: [NetworkSpec] = []
        var seen = Set<String>()
        for broadcast in broadcasts {
            let trimmed = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !isMultiEventService(text: trimmed) else { continue }
            let key = MatchText.networkKey(trimmed)
            guard seen.insert(key).inserted else { continue }
            if let spec = networkSpec(for: trimmed) {
                specs.append(spec)
            }
        }
        return specs
    }

    private static func containsNetwork(spec: NetworkSpec, in tokens: [String]) -> Bool {
        for pattern in spec.patterns where tokens.count >= pattern.count {
            let limit = tokens.count - pattern.count
            var start = 0
            while start <= limit {
                if MatchText.matches(pattern, at: start, in: tokens),
                   occurrenceIsNetworkEvidence(pattern: pattern, at: start, in: tokens, spec: spec) {
                    return true
                }
                start += 1
            }
        }
        return false
    }

    private static func occurrenceIsNetworkEvidence(
        pattern: [String],
        at start: Int,
        in tokens: [String],
        spec: NetworkSpec
    ) -> Bool {
        if spec.canonical == "espn", start > 0, siblingNetworkFollowers.contains(tokens[start - 1]) {
            return false
        }
        let followerIndex = start + pattern.count
        guard followerIndex < tokens.count else { return true }
        let follower = tokens[followerIndex]
        var advance = 0
        if isNumberToken(follower) {
            if spec.allowsStationNumber {
                advance = 1
            } else if spec.canonical == "espn" {
                guard follower == "1" else { return false }
                advance = 1
            } else {
                return false
            }
        }
        let checkIndex = followerIndex + advance
        if checkIndex < tokens.count {
            if siblingNetworkFollowers.contains(tokens[checkIndex]) { return false }
        }
        return true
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
