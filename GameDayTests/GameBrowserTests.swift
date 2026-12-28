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
}
