import XCTest
@testable import GameDay

final class ChannelLabelTests: XCTestCase {
    private func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private var slateNow: Date { utc(2026, 12, 27, 18, 30) }

    func testEmptyNFLSlotIsPlaceholder() {
        let label = ChannelLabelParser.parse("NFL  | 01 -", labelUpdatedAt: slateNow, now: slateNow)
        XCTAssertEqual(label.slot, ChannelSlot(series: "NFL", number: 1))
        XCTAssertTrue(label.isPlaceholder)
        XCTAssertFalse(label.hasEnded)
        XCTAssertNil(label.date)
        XCTAssertFalse(label.fits(eventStart: slateNow, labelUpdatedAt: slateNow))
    }

    func testNFLSlotWithShowAndTimeHasEventText() {
        let updated = slateNow.addingTimeInterval(-5 * 86400)
        let label = ChannelLabelParser.parse("NFL  | 16 - MNF 8:15pm Giants at Lions", labelUpdatedAt: updated, now: slateNow)
        XCTAssertEqual(label.slot, ChannelSlot(series: "NFL", number: 16))
        XCTAssertNil(label.date)
        XCTAssertFalse(label.hasEnded)
        XCTAssertFalse(label.isPlaceholder)
        XCTAssertTrue((label.eventText ?? "").contains("Giants at Lions"))
        XCTAssertEqual(label.slotDisplayName(labelUpdatedAt: updated, now: slateNow), "NFL 16 · Giants at Lions")
    }

    func testNFLGamePassSlotHasNoDate() {
        let label = ChannelLabelParser.parse(
            "NFL Game Pass 1 : Tampa Bay Buccaneers @ Atlanta Falcons 1:00 PM",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.slot, ChannelSlot(series: "NFL Game Pass", number: 1))
        XCTAssertNil(label.date)
        XCTAssertFalse(label.isPlaceholder)
        XCTAssertTrue((label.eventText ?? "").contains("Tampa Bay Buccaneers @ Atlanta Falcons"))
    }

    func testPlaceholderVariants() {
        let cases: [(String, ChannelSlot)] = [
            ("NFL Game Pass 11 :", ChannelSlot(series: "NFL Game Pass", number: 11)),
            ("NCAAF 17:", ChannelSlot(series: "NCAAF", number: 17)),
            (":Disney+ USA  35", ChannelSlot(series: "Disney+ USA", number: 35)),
            ("RugbyPass 04ⓧ: No Scheduled Event", ChannelSlot(series: "RugbyPass", number: 4))
        ]
        for (name, slot) in cases {
            let label = ChannelLabelParser.parse(name, labelUpdatedAt: slateNow, now: slateNow)
            XCTAssertTrue(label.isPlaceholder, name)
            XCTAssertEqual(label.slot, slot, name)
            XCTAssertFalse(label.fits(eventStart: slateNow, labelUpdatedAt: slateNow), name)
        }
    }

    func testFuboCanadaDatedSlot() {
        let label = ChannelLabelParser.parse(
            "Atlanta Falcons vs Tampa Bay Buccaneers @ Dec 27 1:00 PM :Fubo Canada  09",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2026, 12, 27, 13, 0)))
        XCTAssertEqual(label.slot, ChannelSlot(series: "Fubo Canada", number: 9))
        XCTAssertFalse(label.isPlaceholder)
        XCTAssertTrue(label.fits(eventStart: utc(2026, 12, 27, 18, 0), labelUpdatedAt: slateNow))
    }

    func testInvalidPMIsIgnored() {
        let label = ChannelLabelParser.parse(
            "Jaguars vs Cowboys @ Dec 27 19:00 PM :Peacock Event  04",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2026, 12, 27, 19, 0)))
        XCTAssertEqual(label.slot, ChannelSlot(series: "Peacock Event", number: 4))
    }

    func test24HourDateWithoutAmPm() {
        let label = ChannelLabelParser.parse(
            "Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00 :FOX ONE  12",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2026, 12, 27, 13, 0)))
        XCTAssertEqual(label.slot, ChannelSlot(series: "FOX ONE", number: 12))
    }

    func testBeinTimestamp() {
        let label = ChannelLabelParser.parse(
            "TOD EV 30|  NFL: Las Vegas Raiders vs Denver Broncos - Arabic Audio | beIN SPORTS 8 AR (2026-12-20 21:05:00)",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2026, 12, 20, 21, 5)))
        XCTAssertTrue((label.eventText ?? "").contains("Las Vegas Raiders vs Denver Broncos"))
    }

    func testNZDAZNDateAndYear() {
        let updated = Date(timeIntervalSince1970: 1_727_029_259)
        let label = ChannelLabelParser.parse(
            "NZ-DAZN 18 HD (D): NFL Game Pass| Falcons @ Buccaneers| Sun 27 Oct 17:00",
            labelUpdatedAt: updated,
            now: updated
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2024, 10, 27, 17, 0)))
        XCTAssertTrue((label.eventText ?? "").contains("Falcons @ Buccaneers"))
    }

    func testRugbyPassOrdinalDate() {
        let updated = utc(2025, 11, 9, 12, 0)
        let label = ChannelLabelParser.parse(
            "RugbyPass 02ⓧ: Wales v Argentina | Sun 9th Nov 3:10PM UK",
            labelUpdatedAt: updated,
            now: updated
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2025, 11, 9, 15, 10)))
        XCTAssertEqual(label.slot, ChannelSlot(series: "RugbyPass", number: 2))
        XCTAssertTrue((label.eventText ?? "").contains("Wales v Argentina"))
    }

    func testEndedLabel() {
        let label = ChannelLabelParser.parse(
            "End | Buccaneers vs. Falcons | all | PRIME-CA",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertTrue(label.hasEnded)
        XCTAssertFalse(label.isPlaceholder)
        XCTAssertFalse(label.fits(eventStart: utc(2026, 12, 27, 18, 0), labelUpdatedAt: slateNow))
    }

    func testNHLSlotNoDate() {
        let label = ChannelLabelParser.parse(
            "NHL | 01 - 2pm Golden Knights @ Wild",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.slot, ChannelSlot(series: "NHL", number: 1))
        XCTAssertNil(label.date)
        XCTAssertFalse(label.isPlaceholder)
        XCTAssertTrue((label.eventText ?? "").contains("Golden Knights @ Wild"))
    }

    func testOrdinaryLabelsAreNotPlaceholdersAndUndated() {
        let labels = ["US ESPN", "NFL | 49ERS", "FOX SPORTS 1"].map {
            ChannelLabelParser.parse($0, labelUpdatedAt: slateNow, now: slateNow)
        }
        for label in labels {
            XCTAssertFalse(label.isPlaceholder, label.raw)
            XCTAssertNil(label.date, label.raw)
            XCTAssertNil(label.slot, label.raw)
        }
    }

    func testRematchWeeksLaterDoesNotFit() {
        let label = ChannelLabelParser.parse(
            "NFL Game Pass 1 : Tampa Bay Buccaneers @ Atlanta Falcons 1:00 PM",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        let laterStart = slateNow.addingTimeInterval(21 * 86400)
        XCTAssertFalse(label.fits(eventStart: laterStart, labelUpdatedAt: slateNow))
        XCTAssertTrue(label.fits(eventStart: slateNow.addingTimeInterval(7 * 86400), labelUpdatedAt: slateNow))
    }

    func testPreviousDayInSeriesDoesNotFit() {
        let updated = utc(2026, 6, 8, 12, 0)
        let label = ChannelLabelParser.parse(
            "NFL: Bills vs Jets @ Jun 9 7:00 PM :FOX ONE  05",
            labelUpdatedAt: updated,
            now: updated
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2026, 6, 9, 19, 0)))
        XCTAssertFalse(label.fits(eventStart: utc(2026, 6, 10, 23, 0), labelUpdatedAt: updated))
        XCTAssertFalse(label.fits(eventStart: utc(2026, 6, 11, 23, 0), labelUpdatedAt: updated))
    }

    func testNewYearRollover() {
        let updated = utc(2027, 1, 1, 2, 0)
        let label = ChannelLabelParser.parse(
            "NFL: Jets vs Browns @ Dec 31 8:00 PM :FOX ONE  01",
            labelUpdatedAt: updated,
            now: updated
        )
        XCTAssertEqual(label.date, .instantAsUTC(utc(2026, 12, 31, 20, 0)))
        XCTAssertTrue(label.fits(eventStart: utc(2026, 12, 31, 20, 0), labelUpdatedAt: updated))
    }

    func testDayDateFitsWithinOneNewYorkDay() {
        let label = ChannelLabelParser.parse(
            "NFL: Jets vs Browns @ Dec 28 :FOX ONE  01",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(label.date, .day(year: 2026, month: 12, day: 28))
        // 2026-12-27 21:25 UTC is the evening of Dec 27 in New York.
        XCTAssertTrue(label.fits(eventStart: utc(2026, 12, 27, 21, 25), labelUpdatedAt: slateNow))
        XCTAssertFalse(label.fits(eventStart: utc(2026, 12, 26, 18, 0), labelUpdatedAt: slateNow))
    }

    func testSlotDisplayName() {
        let recent = slateNow.addingTimeInterval(-5 * 86400)
        let live = ChannelLabelParser.parse(
            "NFL  | 16 - MNF 8:15pm Giants at Lions",
            labelUpdatedAt: recent,
            now: slateNow
        )
        XCTAssertEqual(live.slotDisplayName(labelUpdatedAt: recent, now: slateNow), "NFL 16 · Giants at Lions")

        let blank = ChannelLabelParser.parse("NFL  | 01 -", labelUpdatedAt: slateNow, now: slateNow)
        XCTAssertEqual(blank.slotDisplayName(labelUpdatedAt: slateNow, now: slateNow), "NFL 01 · No game assigned")

        let dated = ChannelLabelParser.parse(
            "Atlanta Falcons vs Tampa Bay Buccaneers @ Dec 27 1:00 PM :Fubo Canada  09",
            labelUpdatedAt: slateNow,
            now: slateNow
        )
        XCTAssertEqual(
            dated.slotDisplayName(labelUpdatedAt: slateNow, now: slateNow.addingTimeInterval(10 * 86400)),
            "Fubo Canada 09 · No game assigned"
        )

        let ordinary = ChannelLabelParser.parse("US ESPN", labelUpdatedAt: slateNow, now: slateNow)
        XCTAssertNil(ordinary.slotDisplayName(labelUpdatedAt: slateNow, now: slateNow))
    }
}
