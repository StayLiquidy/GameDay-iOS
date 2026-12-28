import XCTest
@testable import GameDay

@MainActor
final class AppModelPhase2Tests: XCTestCase {
    func testMatchedFeedsWaitsForNewestRebuild() async throws {
        let model = AppModel()
        model.disabledCategoryIDs = []
        model.smartExcludedStreamIDs = []
        let now = Date()
        let event = SportsEvent(
            id: "race-event",
            title: "Alpha at Beta",
            sport: .nfl,
            league: "NFL",
            start: now.addingTimeInterval(3600),
            status: "Q1",
            state: "in",
            teams: [
                SportsTeam(name: "Alpha", shortName: "Alpha", abbreviation: "A"),
                SportsTeam(name: "Beta", shortName: "Beta", abbreviation: "B")
            ],
            broadcasts: [],
            score: nil
        )
        model.events = [event]
        model.categories = [LiveCategory(id: "1", name: "NFL")]
        let added = Int(now.timeIntervalSince1970)
        let eventChannel = LiveChannel(streamID: 1, name: "NFL: Alpha vs Beta", categoryID: "1", addedTimestamp: added)
        let smallChannels = [eventChannel] + (0..<6_000).map { index in
            LiveChannel(
                streamID: 100 + index,
                name: "|US| Sports \(index) HD",
                categoryID: "1",
                addedTimestamp: added
            )
        }
        let largeChannels = [eventChannel] + (0..<30_000).map { index in
            LiveChannel(
                streamID: 200_000 + index,
                name: "|US| Sports \(index) HD",
                categoryID: "1",
                addedTimestamp: added
            )
        }
        model.channels = smallChannels
        model.setCategory("1", enabled: true)
        let feedsTask = Task { await model.matchedFeeds(for: event) }
        try? await Task.sleep(for: .milliseconds(60))
        model.channels = largeChannels
        model.setCategory("1", enabled: true)
        let feeds = await feedsTask.value
        XCTAssertEqual(feeds.first { $0.channel.id == eventChannel.id }?.tier, .confirmed)
    }
}
