import XCTest
@testable import GameDay

final class SmartSelectionRefreshTests: XCTestCase {
    func testRelabeledSlotBecomesIncluded() {
        let category = LiveCategory(id: "35", name: "US: General")
        let config = SmartSelectionConfig.default
        let oldChannel = LiveChannel(streamID: 35, name: ":Disney+ USA 35", categoryID: "35")
        let oldExcluded = SmartSelectionRefresh.recompute(
            channels: [oldChannel],
            categories: [category],
            config: config,
            overriddenCategoryIDs: []
        )
        XCTAssertTrue(oldExcluded.contains(35))

        let relabeled = LiveChannel(
            streamID: 35,
            name: "NFL: Giants vs Lions",
            categoryID: "35",
            addedTimestamp: 1_798_416_000
        )
        let newExcluded = SmartSelectionRefresh.recompute(
            channels: [relabeled],
            categories: [category],
            config: config,
            overriddenCategoryIDs: []
        )
        XCTAssertFalse(newExcluded.contains(35))
    }

    func testReenabledCategoryStaysIncluded() {
        let category = LiveCategory(id: "uk", name: "UK: Sports")
        let otherCategory = LiveCategory(id: "uk-news", name: "UK: News")
        let config = SmartSelectionConfig(countries: ["US"], sports: [.nfl], keepUnlabeled: true)
        let reenabled = LiveChannel(streamID: 9, name: "Sky Sports NFL", categoryID: "uk")
        let stillDisabled = LiveChannel(streamID: 10, name: "Sky News", categoryID: "uk-news")

        let withoutOverride = SmartSelectionRefresh.recompute(
            channels: [reenabled, stillDisabled],
            categories: [category, otherCategory],
            config: config,
            overriddenCategoryIDs: []
        )
        XCTAssertEqual(withoutOverride, [9, 10])

        let withOverride = SmartSelectionRefresh.recompute(
            channels: [reenabled, stillDisabled],
            categories: [category, otherCategory],
            config: config,
            overriddenCategoryIDs: ["uk"]
        )
        XCTAssertEqual(withOverride, [10])
    }

    func testOverridesInferredFromSavedState() {
        let overriddenCategory = LiveCategory(id: "overridden", name: "US: General")
        let excludedCategory = LiveCategory(id: "excluded", name: "US: General")
        let keptCategory = LiveCategory(id: "kept", name: "US: NFL")
        let channels = [
            LiveChannel(streamID: 11, name: ":Disney+ USA 35", categoryID: "overridden"),
            LiveChannel(streamID: 12, name: ":Disney+ USA 36", categoryID: "excluded"),
            LiveChannel(streamID: 13, name: "NFL: Giants vs Lions", categoryID: "kept")
        ]

        let overrides = SmartSelectionRefresh.inferredOverrides(
            excluded: [12],
            channels: channels,
            categories: [overriddenCategory, excludedCategory, keptCategory],
            config: SmartSelectionConfig.default
        )
        XCTAssertEqual(overrides, ["overridden"])
    }

    func testNoSmartSelectionStaysOff() {
        let category = LiveCategory(id: "general", name: "US: General")
        let channels = [LiveChannel(streamID: 35, name: ":Disney+ USA 35", categoryID: "general")]
        let config = SmartSelectionConfig.default
        let overrides = SmartSelectionRefresh.inferredOverrides(
            excluded: [],
            channels: channels,
            categories: [category],
            config: config
        )
        XCTAssertEqual(overrides, ["general"])
        let excluded = SmartSelectionRefresh.recompute(
            channels: channels,
            categories: [category],
            config: config,
            overriddenCategoryIDs: overrides
        )
        XCTAssertTrue(excluded.isEmpty)
    }
}
