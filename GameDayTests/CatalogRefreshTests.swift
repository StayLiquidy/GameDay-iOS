import XCTest
@testable import GameDay

final class CatalogRefreshTests: XCTestCase {
    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    func testStaleAfterThirtyMinutes() {
        let now = date(1_800_000_000)
        XCTAssertFalse(CatalogRefreshPolicy.isStale(fetchedAt: now.addingTimeInterval(-1799), now: now))
        XCTAssertTrue(CatalogRefreshPolicy.isStale(fetchedAt: now.addingTimeInterval(-1800), now: now))
        XCTAssertTrue(CatalogRefreshPolicy.isStale(fetchedAt: nil, now: now))
        XCTAssertTrue(CatalogRefreshPolicy.isStale(fetchedAt: now.addingTimeInterval(60), now: now))
        XCTAssertEqual(CatalogRefreshPolicy.maximumAge, 1800)
    }

    func testChannelDecodesGuideIDAndUpdateTime() throws {
        let stringData = Data(#"{"stream_id":42,"name":"Test Channel","category_id":"7","epg_channel_id":"guide-42","added":"1798416000"}"#.utf8)
        let fromString = try JSONDecoder().decode(LiveChannel.self, from: stringData)
        XCTAssertEqual(fromString.epgChannelID, "guide-42")
        XCTAssertEqual(fromString.addedTimestamp, 1_798_416_000)
        XCTAssertEqual(fromString.labelUpdatedAt, Date(timeIntervalSince1970: 1_798_416_000))

        let numericData = Data(#"{"stream_id":43,"name":"Other Channel","category_id":"7","epg_channel_id":"","added":1798416001}"#.utf8)
        let fromNumber = try JSONDecoder().decode(LiveChannel.self, from: numericData)
        XCTAssertNil(fromNumber.epgChannelID)
        XCTAssertEqual(fromNumber.addedTimestamp, 1_798_416_001)
        XCTAssertEqual(fromNumber.labelUpdatedAt, Date(timeIntervalSince1970: 1_798_416_001))

        let explicit = LiveChannel(
            streamID: 44, name: "Explicit", categoryID: "7",
            epgChannelID: "guide-44", addedTimestamp: 1_798_416_002
        )
        XCTAssertEqual(explicit.epgChannelID, "guide-44")
        XCTAssertEqual(explicit.labelUpdatedAt, Date(timeIntervalSince1970: 1_798_416_002))
    }

    func testOldCachedChannelStillDecodes() throws {
        let data = Data(#"{"stream_id":42,"name":"Old Channel","category_id":"7"}"#.utf8)
        let channel = try JSONDecoder().decode(LiveChannel.self, from: data)
        XCTAssertEqual(channel.streamID, 42)
        XCTAssertEqual(channel.name, "Old Channel")
        XCTAssertNil(channel.epgChannelID)
        XCTAssertNil(channel.addedTimestamp)
        XCTAssertNil(channel.labelUpdatedAt)
    }

    func testEmptyChannelsAreRejected() {
        let current = (
            categories: [LiveCategory(id: "1", name: "Sports")],
            channels: [LiveChannel(streamID: 1, name: "Old", categoryID: "1")]
        )
        let accepted = CatalogMerge.accept(
            newCategories: [LiveCategory(id: "2", name: "News")],
            newChannels: [],
            current: current
        )
        XCTAssertNil(accepted)
    }

    func testFailedChannelsAreRejected() {
        let current = (
            categories: [LiveCategory(id: "1", name: "Sports")],
            channels: [LiveChannel(streamID: 1, name: "Old", categoryID: "1")]
        )
        let accepted = CatalogMerge.accept(
            newCategories: [LiveCategory(id: "2", name: "News")],
            newChannels: nil,
            current: current
        )
        XCTAssertNil(accepted)
    }

    func testMissingCategoriesKeepCurrentOnes() {
        let current = (
            categories: [LiveCategory(id: "1", name: "Sports")],
            channels: [LiveChannel(streamID: 1, name: "Old", categoryID: "1")]
        )
        let newChannels = [LiveChannel(streamID: 2, name: "New", categoryID: "1")]

        let missing = CatalogMerge.accept(newCategories: nil, newChannels: newChannels, current: current)
        XCTAssertEqual(missing?.categories, current.categories)
        XCTAssertEqual(missing?.channels, newChannels)

        let empty = CatalogMerge.accept(newCategories: [], newChannels: newChannels, current: current)
        XCTAssertEqual(empty?.categories, current.categories)
        XCTAssertEqual(empty?.channels, newChannels)
    }

    func testSnapshotRemovesDuplicateCategoriesAndChannelsKeepingFirst() {
        let categories = [
            LiveCategory(id: "1", name: "Alpha"),
            LiveCategory(id: "2", name: "Zebra"),
            LiveCategory(id: "1", name: "Duplicate Alpha")
        ]
        let channels = [
            LiveChannel(streamID: 11, name: "First Channel", categoryID: "1"),
            LiveChannel(streamID: 12, name: "Second Channel", categoryID: "2"),
            LiveChannel(streamID: 11, name: "Duplicate Channel", categoryID: "2")
        ]

        let snapshot = CatalogSnapshot.build(categories: categories, channels: channels)
        XCTAssertEqual(snapshot.categories, [
            LiveCategory(id: "1", name: "Alpha"),
            LiveCategory(id: "2", name: "Zebra")
        ])
        XCTAssertEqual(snapshot.channels.map(\.id), [11, 12])
        XCTAssertEqual(snapshot.channels.first?.name, "First Channel")
        XCTAssertEqual(snapshot.categoryNames, ["1": "Alpha", "2": "Zebra"])
        XCTAssertEqual(snapshot.channelCounts, ["1": 1, "2": 1])
    }

    func testSnapshotSortsAndIndexes() async {
        let categories = [
            LiveCategory(id: "2", name: "Zebra"),
            LiveCategory(id: "1", name: "Alpha")
        ]
        let channels = [
            LiveChannel(streamID: 12, name: "Zulu", categoryID: "2"),
            LiveChannel(streamID: 11, name: "Apple", categoryID: "1"),
            LiveChannel(streamID: 13, name: "Mango", categoryID: nil)
        ]
        let snapshot = await Task.detached(priority: .userInitiated) {
            CatalogSnapshot.build(categories: categories, channels: channels)
        }.value

        XCTAssertEqual(snapshot.categories.map(\.name), ["Alpha", "Zebra"])
        XCTAssertEqual(snapshot.channels.map(\.name), ["Apple", "Mango", "Zulu"])
        XCTAssertEqual(snapshot.categoryNames, ["1": "Alpha", "2": "Zebra"])
        XCTAssertEqual(snapshot.channelCounts, ["1": 1, "2": 1, "": 1])
        XCTAssertEqual(snapshot.searchIndex[11], "apple alpha")
        XCTAssertEqual(snapshot.searchIndex[12], "zulu zebra")
        XCTAssertEqual(snapshot.searchIndex[13], "mango")
    }
}
