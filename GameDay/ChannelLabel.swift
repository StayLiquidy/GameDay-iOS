import Foundation

struct ChannelSlot: Hashable, Sendable {
    let series: String
    let number: Int
}

enum LabelDate: Hashable, Sendable {
    case instantAsUTC(Date)
    case day(year: Int, month: Int, day: Int)
}

struct ChannelLabel: Hashable, Sendable {
    let raw: String
    let slot: ChannelSlot?
    let eventText: String?
    let date: LabelDate?
    let hasEnded: Bool
    let isPlaceholder: Bool

    func fits(eventStart: Date, labelUpdatedAt: Date?) -> Bool {
        if hasEnded || isPlaceholder { return false }
        switch date {
        case .instantAsUTC(let instant):
            return abs(instant.timeIntervalSince(eventStart)) <= 14 * 3600
        case .day(let year, let month, let day):
            return Self.dayDistance(year: year, month: month, day: day, from: eventStart) <= 1
        case nil:
            guard let labelUpdatedAt else { return true }
            return eventStart.timeIntervalSince(labelUpdatedAt) <= 8 * 86400
        }
    }

    func slotDisplayName(labelUpdatedAt: Date?, now: Date) -> String? {
        guard let slot else { return nil }
        let padded = String(format: "%02d", slot.number)
        let prefix = "\(slot.series) \(padded)"
        guard !isPlaceholder, !hasEnded, let eventText, !eventText.isEmpty,
              !isStaleForDisplay(labelUpdatedAt: labelUpdatedAt, now: now) else {
            return "\(prefix) · No game assigned"
        }
        return "\(prefix) · \(eventText)"
    }

    private func isStaleForDisplay(labelUpdatedAt: Date?, now: Date) -> Bool {
        switch date {
        case .instantAsUTC(let instant):
            return abs(instant.timeIntervalSince(now)) > 24 * 3600
        case .day(let year, let month, let day):
            return Self.dayDistance(year: year, month: month, day: day, from: now) > 1
        case nil:
            guard let labelUpdatedAt else { return false }
            return now.timeIntervalSince(labelUpdatedAt) > 8 * 86400
        }
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    private static let newYorkCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? TimeZone(secondsFromGMT: -5 * 3600)!
        return calendar
    }()

    private static func dayDistance(year: Int, month: Int, day: Int, from date: Date) -> Int {
        let eventParts = newYorkCalendar.dateComponents([.year, .month, .day], from: date)
        guard let eventDay = utcCalendar.date(from: DateComponents(
            year: eventParts.year, month: eventParts.month, day: eventParts.day
        )), let labelDay = utcCalendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return Int.max
        }
        let difference = utcCalendar.dateComponents([.day], from: eventDay, to: labelDay).day ?? 0
        return abs(difference)
    }
}

enum ChannelLabelParser {
    private struct CompiledRegex: @unchecked Sendable {
        let expression: NSRegularExpression

        init(_ pattern: String, options: NSRegularExpression.Options = []) {
            expression = try! NSRegularExpression(pattern: pattern, options: options)
        }

        func firstMatch(in text: String) -> NSTextCheckingResult? {
            expression.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text))
        }

        func replacingMatches(in text: String, with template: String) -> String {
            expression.stringByReplacingMatches(
                in: text,
                options: [],
                range: NSRange(text.startIndex..<text.endIndex, in: text),
                withTemplate: template
            )
        }
    }

    private struct DateMatch {
        let date: LabelDate
        let range: NSRange
    }

    private static let endedRegex = CompiledRegex(#"^\s*end\s*\|"#, options: [.caseInsensitive])
    private static let slotPipeFirst = CompiledRegex(#"^\s*(.+?)\s*\|\s*(\d{1,3})\s*-\s*(.*)$"#)
    private static let slotPipeLast = CompiledRegex(#"^\s*(.+?)\s+(\d{1,3})\s*\|\s*(.*)$"#)
    private static let slotColonPrefix = CompiledRegex(#"^\s*(.+?)\s+(\d{1,3})\s*(?:ⓧ)?\s*:(?!\d)\s*(.*)$"#)
    private static let slotColonSuffix = CompiledRegex(#"^(.*?):\s*([A-Za-z][A-Za-z0-9+ .&'()/-]*?)\s+(\d{1,3})\s*$"#)

    private static let isoDateRegex = CompiledRegex(
        #"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?"#
    )
    private static let monthFirstRegex = CompiledRegex(
        #"(?i)\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?,?\s*(?:(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?)?(?:\s*(?:UK|GMT|UTC|ET|PT|CT|MT)\b)?"#
    )
    private static let dayFirstRegex = CompiledRegex(
        #"(?i)(?:(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*\.?,?\s+)?\b(\d{1,2})(?:st|nd|rd|th)?\s+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)[a-z]*\.?,?\s*(?:(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(AM|PM)?)?(?:\s*(?:UK|GMT|UTC|ET|PT|CT|MT)\b)?"#
    )

    private static let emptyParensRegex = CompiledRegex(#"\(\s*\)"#)
    private static let leadingMarkerRegex = CompiledRegex(#"(?i)^\s*(?:Live|Next|End)\s*\|\s*"#)
    private static let leadingSportRegex = CompiledRegex(
        #"(?i)^\s*(?:(?:NFL|NCAAF|NCAAB|NHL|NBA|MLB|WNBA|Soccer|Football|Basketball|Hockey|Racing|UFC|MMA|Boxing|Rugby|Tennis|Cricket)\s*:\s*)+"#
    )
    private static let leadingTimeRegex = CompiledRegex(
        #"^(?:[A-Z]{2,5}\s+)?(?i:\d{1,2}:\d{2}\s*(?:AM|PM)?|\d{1,2}\s*(?:AM|PM))\s+"#
    )
    private static let trailingTimeRegex = CompiledRegex(
        #"(?i:\s+\d{1,2}:\d{2}(?::\d{2})?\s*(?:AM|PM)?)\s*(?:UK|GMT|UTC|ET|PT|CT|MT)?\s*$"#
    )
    private static let whitespaceRegex = CompiledRegex(#"\s+"#)

    private static let monthNumbers: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12
    ]

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func parse(_ name: String, labelUpdatedAt: Date?, now: Date) -> ChannelLabel {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasEnded = isEnded(trimmed)
        var working = trimmed
        var slot: ChannelSlot?

        if let extracted = extractSlot(from: working) {
            slot = extracted.slot
            working = extracted.remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var workingLower = working.lowercased()
        var isPlaceholder = false
        if workingLower.contains("no scheduled event") {
            isPlaceholder = true
            working = ""
            workingLower = ""
        }

        var date: LabelDate?
        if !working.isEmpty, let extraction = extractDate(from: working, lower: workingLower, labelUpdatedAt: labelUpdatedAt, now: now) {
            date = extraction.date
            if let range = Range(extraction.range, in: working) {
                working = working.replacingCharacters(in: range, with: " ")
                workingLower = working.lowercased()
            }
        }

        let cleaned = working.isEmpty ? "" : cleanEventText(working, lower: workingLower)
        let eventText = cleaned.isEmpty ? nil : cleaned
        if eventText == nil && slot != nil {
            isPlaceholder = true
        }

        return ChannelLabel(
            raw: name,
            slot: slot,
            eventText: eventText,
            date: date,
            hasEnded: hasEnded,
            isPlaceholder: isPlaceholder
        )
    }

    private static func isEnded(_ text: String) -> Bool {
        guard text.count >= 3, text.prefix(3).lowercased() == "end" else { return false }
        return endedRegex.firstMatch(in: text) != nil
    }

    private static func extractSlot(from text: String) -> (slot: ChannelSlot, remainder: String)? {
        if text.contains("|") {
            let pipePatterns: [(CompiledRegex, Int, Int, Int)] = [
                (slotPipeFirst, 1, 2, 3),
                (slotPipeLast, 1, 2, 3)
            ]
            for (regex, seriesGroup, numberGroup, remainderGroup) in pipePatterns {
                guard let match = regex.firstMatch(in: text),
                      let series = group(match, seriesGroup, in: text),
                      let numberText = group(match, numberGroup, in: text),
                      let number = Int(numberText),
                      let remainder = group(match, remainderGroup, in: text) else { continue }
                return (ChannelSlot(series: collapseSpaces(series), number: number), remainder)
            }
        }
        guard text.contains(":") else { return nil }
        // A trailing " :Series NN" suffix must win over a prefix colon slot so a
        // date such as "Dec 28 :FOX ONE 01" is not read as series "…Dec", 28.
        if let match = slotColonSuffix.firstMatch(in: text),
           let remainder = group(match, 1, in: text),
           let series = group(match, 2, in: text),
           let numberText = group(match, 3, in: text),
           let number = Int(numberText) {
            let colonPrefix = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
            // Only use a suffix when it actually follows a colon; the prefix
            // patterns handle "Series NN:" at the start of the label.
            if !colonPrefix.isEmpty || text.hasPrefix(":") {
                return (ChannelSlot(series: collapseSpaces(series), number: number), remainder)
            }
        }
        if let match = slotColonPrefix.firstMatch(in: text),
           let series = group(match, 1, in: text),
           let numberText = group(match, 2, in: text),
           let number = Int(numberText),
           let remainder = group(match, 3, in: text) {
            return (ChannelSlot(series: collapseSpaces(series), number: number), remainder)
        }
        return nil
    }

    private static let monthAbbreviations = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func extractDate(from text: String, lower: String, labelUpdatedAt: Date?, now: Date) -> DateMatch? {
        let reference = labelUpdatedAt ?? now
        var candidates: [DateMatch] = []

        if text.contains("-"), let match = isoDateRegex.firstMatch(in: text),
           let yearText = group(match, 1, in: text), let year = Int(yearText),
           let monthText = group(match, 2, in: text), let month = Int(monthText),
           let dayText = group(match, 3, in: text), let day = Int(dayText) {
            let hourText = group(match, 4, in: text)
            if let hourText, let hour = Int(hourText),
               let minuteText = group(match, 5, in: text), let minute = Int(minuteText) {
                let second = group(match, 6, in: text).flatMap(Int.init) ?? 0
                if let time = normalizedTime(hour: hour, minute: minute, second: second, meridiem: nil),
                   let date = utcDate(year: year, month: month, day: day, hour: time.hour, minute: time.minute, second: time.second) {
                    candidates.append(DateMatch(date: .instantAsUTC(date), range: match.range(at: 0)))
                }
            } else if utcDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0) != nil {
                candidates.append(DateMatch(date: .day(year: year, month: month, day: day), range: match.range(at: 0)))
            }
        }

        if monthAbbreviations.contains(where: { lower.contains($0) }) {
            if let match = monthFirstRegex.firstMatch(in: text),
               let monthText = group(match, 1, in: text),
               let month = monthNumbers[monthText.lowercased()],
               let dayText = group(match, 2, in: text), let day = Int(dayText),
               let dateMatch = buildMonthDayDate(match, month: month, day: day, hourGroup: 3, minuteGroup: 4, secondGroup: 5, meridiemGroup: 6, in: text, reference: reference) {
                candidates.append(dateMatch)
            }

            if let match = dayFirstRegex.firstMatch(in: text),
               let dayText = group(match, 1, in: text), let day = Int(dayText),
               let monthText = group(match, 2, in: text),
               let month = monthNumbers[monthText.lowercased()],
               let dateMatch = buildMonthDayDate(match, month: month, day: day, hourGroup: 3, minuteGroup: 4, secondGroup: 5, meridiemGroup: 6, in: text, reference: reference) {
                candidates.append(dateMatch)
            }
        }

        return candidates.min { left, right in
            if left.range.location != right.range.location { return left.range.location < right.range.location }
            return left.range.length > right.range.length
        }
    }

    private static func buildMonthDayDate(
        _ match: NSTextCheckingResult,
        month: Int,
        day: Int,
        hourGroup: Int,
        minuteGroup: Int,
        secondGroup: Int,
        meridiemGroup: Int,
        in text: String,
        reference: Date
    ) -> DateMatch? {
        guard let year = resolvedYear(month: month, day: day, reference: reference) else { return nil }
        if let hourText = group(match, hourGroup, in: text),
           let hour = Int(hourText),
           let minuteText = group(match, minuteGroup, in: text),
           let minute = Int(minuteText) {
            let second = group(match, secondGroup, in: text).flatMap(Int.init) ?? 0
            let meridiem = group(match, meridiemGroup, in: text)
            guard let time = normalizedTime(hour: hour, minute: minute, second: second, meridiem: meridiem),
                  let date = utcDate(year: year, month: month, day: day, hour: time.hour, minute: time.minute, second: time.second) else {
                return nil
            }
            return DateMatch(date: .instantAsUTC(date), range: match.range(at: 0))
        }
        guard utcDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0) != nil else {
            return nil
        }
        return DateMatch(date: .day(year: year, month: month, day: day), range: match.range(at: 0))
    }

    private static func normalizedTime(hour: Int, minute: Int, second: Int, meridiem: String?) -> (hour: Int, minute: Int, second: Int)? {
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second) else { return nil }
        guard let meridiem = meridiem?.uppercased(), !meridiem.isEmpty else {
            return (hour, minute, second)
        }
        if hour > 12 { return (hour, minute, second) }
        let base = hour % 12
        return (meridiem == "PM" ? base + 12 : base, minute, second)
    }

    private static func resolvedYear(month: Int, day: Int, reference: Date) -> Int? {
        let referenceYear = utcCalendar.component(.year, from: reference)
        var bestYear: Int?
        var bestDifference = TimeInterval.greatestFiniteMagnitude
        for year in (referenceYear - 1)...(referenceYear + 1) {
            guard let candidate = utcDate(year: year, month: month, day: day, hour: 12, minute: 0, second: 0) else {
                continue
            }
            let difference = abs(candidate.timeIntervalSince(reference))
            if difference < bestDifference {
                bestDifference = difference
                bestYear = year
            }
        }
        return bestYear
    }

    private static func utcDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date? {
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        )
        guard let date = utcCalendar.date(from: components) else { return nil }
        let check = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard check.year == year, check.month == month, check.day == day,
              check.hour == hour, check.minute == minute, check.second == second else {
            return nil
        }
        return date
    }

    private static func cleanEventText(_ text: String, lower: String) -> String {
        var value = text
        var changed = false
        if value.contains("("), value.contains(")") {
            let replaced = emptyParensRegex.replacingMatches(in: value, with: " ")
            if replaced != value { value = replaced; changed = true }
        }
        if value.contains("|") {
            let trimmedLower = lower.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedLower.hasPrefix("live") || trimmedLower.hasPrefix("next") || trimmedLower.hasPrefix("end") {
                let replaced = leadingMarkerRegex.replacingMatches(in: value, with: "")
                if replaced != value { value = replaced; changed = true }
            }
        }
        if value.contains(":") {
            let replaced = leadingSportRegex.replacingMatches(in: value, with: "")
            if replaced != value { value = replaced; changed = true }
        }
        if value.contains(":") || lower.contains("am") || lower.contains("pm") {
            let lead = leadingTimeRegex.replacingMatches(in: value, with: "")
            if lead != value { value = lead; changed = true }
            let trail = trailingTimeRegex.replacingMatches(in: value, with: "")
            if trail != value { value = trail; changed = true }
        }
        if value.contains("  ") || value.contains("\n") || value.contains("\t") {
            let collapsed = whitespaceRegex.replacingMatches(in: value, with: " ")
            if collapsed != value { value = collapsed; changed = true }
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r|@,:;-–—"))

        // Leading markers and sport prefixes can sit ahead of each other.
        if changed {
            if value.contains("|") {
                let lowered = value.lowercased()
                if lowered.hasPrefix("live") || lowered.hasPrefix("next") || lowered.hasPrefix("end") {
                    value = leadingMarkerRegex.replacingMatches(in: value, with: "")
                }
            }
            if value.contains(":") {
                value = leadingSportRegex.replacingMatches(in: value, with: "")
            }
            if value.contains("  ") {
                value = whitespaceRegex.replacingMatches(in: value, with: " ")
            }
            return value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r|@,:;-–—"))
        }
        return value
    }

    private static func collapseSpaces(_ text: String) -> String {
        whitespaceRegex
            .replacingMatches(in: text, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let stringRange = Range(range, in: text) else { return nil }
        return String(text[stringRange])
    }
}
