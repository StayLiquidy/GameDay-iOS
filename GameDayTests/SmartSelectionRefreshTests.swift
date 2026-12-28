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

    func testUndoRestoresPreviousConfigAndOverrides() {
        let previousConfig = SmartSelectionConfig(countries: ["US"], sports: [.nfl], keepUnlabeled: true)
        let previous = SmartSelectionState(
            excludedStreamIDs: [1],
            overrideCategoryIDs: ["cat-a"],
            config: previousConfig
        )
        let nextConfig = SmartSelectionConfig(countries: ["UK"], sports: [.soccer], keepUnlabeled: false)
        let result = SmartSelectionResult(config: nextConfig, excludedIDs: [2, 3], rows: [], keptCount: 10)

        let applied = SmartSelectionStateTransitions.apply(result, to: previous)
        XCTAssertEqual(applied.state.excludedStreamIDs, [2, 3])
        XCTAssertEqual(applied.state.overrideCategoryIDs, [])
        XCTAssertEqual(applied.state.config, nextConfig)

        let undone = SmartSelectionStateTransitions.undo(applied.undo)
        XCTAssertEqual(undone, previous)
        XCTAssertEqual(undone.config, previousConfig)
        XCTAssertEqual(undone.overrideCategoryIDs, ["cat-a"])
        XCTAssertEqual(undone.excludedStreamIDs, [1])
    }

    func testRefreshRecomputesWhenStateChangesAndKeepsClearedSelectionOff() {
        let category = LiveCategory(id: "general", name: "US: General")
        let channels = [
            LiveChannel(streamID: 35, name: ":Disney+ USA 35", categoryID: "general"),
            LiveChannel(streamID: 36, name: "NFL: Giants vs Lions", categoryID: "general")
        ]
        let config = SmartSelectionConfig.default
        let activeState = SmartSelectionState(excludedStreamIDs: [35], overrideCategoryIDs: [], config: config)
        let activeInput = SmartSelectionRefresh.input(for: activeState)
        XCTAssertEqual(
            SmartSelectionRefresh.exclusions(channels: channels, categories: [category], input: activeInput),
            [35]
        )
        XCTAssertFalse(SmartSelectionRefresh.shouldRecompute(current: activeInput, computedFor: activeInput))

        let changedConfig = SmartSelectionConfig(countries: ["US"], sports: [.nhl], keepUnlabeled: true)
        let changedInput = SmartSelectionRefresh.input(for: SmartSelectionState(
            excludedStreamIDs: [35], overrideCategoryIDs: [], config: changedConfig
        ))
        XCTAssertTrue(SmartSelectionRefresh.shouldRecompute(current: changedInput, computedFor: activeInput))
        XCTAssertEqual(
            SmartSelectionRefresh.exclusions(channels: channels, categories: [category], input: changedInput),
            [35, 36]
        )

        let overrideInput = SmartSelectionRefresh.input(for: SmartSelectionState(
            excludedStreamIDs: [35], overrideCategoryIDs: ["general"], config: config
        ))
        XCTAssertTrue(SmartSelectionRefresh.shouldRecompute(current: overrideInput, computedFor: activeInput))
        XCTAssertEqual(
            SmartSelectionRefresh.exclusions(channels: channels, categories: [category], input: overrideInput),
            []
        )

        let clearedInput = SmartSelectionRefresh.input(for: SmartSelectionState())
        XCTAssertFalse(clearedInput.isActive)
        XCTAssertTrue(SmartSelectionRefresh.shouldRecompute(current: clearedInput, computedFor: activeInput))
        XCTAssertNil(SmartSelectionRefresh.exclusions(channels: channels, categories: [category], input: clearedInput))
    }

    func testDuplicateCategoryIDsUseFirstCategoryName() {
        let categories = [
            LiveCategory(id: "1", name: "US: General"),
            LiveCategory(id: "1", name: "UK: Sports")
        ]
        let channels = [LiveChannel(streamID: 35, name: ":Disney+ USA 35", categoryID: "1")]

        XCTAssertEqual(
            SmartSelectionRefresh.recompute(
                channels: channels,
                categories: categories,
                config: .default,
                overriddenCategoryIDs: []
            ),
            [35]
        )
        XCTAssertEqual(
            SmartSelectionRefresh.inferredOverrides(
                excluded: [],
                channels: channels,
                categories: categories,
                config: .default
            ),
            ["1"]
        )
        XCTAssertEqual(
            SportsClassifier.preview(channels: channels, categories: categories, config: .default).excludedIDs,
            [35]
        )
    }

    @MainActor
    func testImportRecomputesActiveSmartSelection() async {
        let defaults = UserDefaults.standard
        let keys = [
            "disabledCategoryIDs", "smartExcludedStreamIDs", "smartOverrideCategoryIDs", "smartConfig",
            "browserScoresDefaultV2", "scoresEnabled", "spoilerFree", "finishedGameVisibility",
            "finalObservedAt", "preferBackup", "playbackEngine", "hardwareDecode",
            "asynchronousDecompression", "automaticDeinterlacing", "adaptiveFrameRate", "automaticPiP",
            "scheduleEvents", "lastScheduleRefresh", "scheduleWindowVersion"
        ]
        let backup = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in backup {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        for key in ["disabledCategoryIDs", "smartExcludedStreamIDs", "smartOverrideCategoryIDs", "smartConfig"] {
            defaults.removeObject(forKey: key)
        }

        let model = AppModel()
        let oldCategory = LiveCategory(id: "35", name: "US: General")
        let oldChannels = [LiveChannel(streamID: 35, name: ":Disney+ USA 35", categoryID: "35")]
        model.applySmartSelection(
            SportsClassifier.preview(channels: oldChannels, categories: [oldCategory], config: .default)
        )
        XCTAssertEqual(model.smartExcludedStreamIDs, [35])

        let freshCategory = LiveCategory(id: "35", name: "US: General")
        let freshChannels = [LiveChannel(streamID: 35, name: "NFL: Giants vs Lions", categoryID: "35")]
        let snapshot = CatalogSnapshot.build(categories: [freshCategory], channels: freshChannels)
        let installed = await model.installCatalogSnapshot(
            snapshot,
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        XCTAssertTrue(installed)
        XCTAssertEqual(model.channels.map(\.name), ["NFL: Giants vs Lions"])
        XCTAssertTrue(model.smartExcludedStreamIDs.isEmpty)
        XCTAssertEqual(model.catalogFetchedAt, Date(timeIntervalSince1970: 1_800_000_000))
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
