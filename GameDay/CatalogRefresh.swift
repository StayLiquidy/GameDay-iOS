import Foundation

enum CatalogRefreshPolicy {
    static let maximumAge: TimeInterval = 1800

    static func isStale(fetchedAt: Date?, now: Date) -> Bool {
        guard let fetchedAt, fetchedAt <= now else { return true }
        return now.timeIntervalSince(fetchedAt) >= maximumAge
    }
}

struct CatalogSnapshot: Sendable {
    let categories: [LiveCategory]
    let channels: [LiveChannel]
    let categoryNames: [String: String]
    let channelCounts: [String: Int]
    let searchIndex: [Int: String]

    static func build(categories: [LiveCategory], channels: [LiveChannel]) -> CatalogSnapshot {
        var seenCategoryIDs = Set<String>()
        let uniqueCategories = categories.filter { seenCategoryIDs.insert($0.id).inserted }
        let sortedCategories = uniqueCategories.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        var seenChannelIDs = Set<Int>()
        let uniqueChannels = channels.filter { seenChannelIDs.insert($0.id).inserted }
        let sortedChannels = uniqueChannels.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        let categoryNames = Dictionary(uniqueKeysWithValues: sortedCategories.map { ($0.id, $0.name) })
        var channelCounts: [String: Int] = [:]
        channelCounts.reserveCapacity(sortedCategories.count + 1)
        for channel in sortedChannels {
            channelCounts[channel.categoryID ?? "", default: 0] += 1
        }
        var searchIndex: [Int: String] = [:]
        searchIndex.reserveCapacity(sortedChannels.count)
        for channel in sortedChannels {
            searchIndex[channel.id] = SportsText.normalize(
                "\(channel.name) \(categoryNames[channel.categoryID ?? ""] ?? "")"
            )
        }
        return CatalogSnapshot(
            categories: sortedCategories,
            channels: sortedChannels,
            categoryNames: categoryNames,
            channelCounts: channelCounts,
            searchIndex: searchIndex
        )
    }
}

enum CatalogMerge {
    static func accept(
        newCategories: [LiveCategory]?,
        newChannels: [LiveChannel]?,
        current: (categories: [LiveCategory], channels: [LiveChannel])
    ) -> (categories: [LiveCategory], channels: [LiveChannel])? {
        guard let newChannels, !newChannels.isEmpty else { return nil }
        let categories: [LiveCategory]
        if let newCategories, !newCategories.isEmpty {
            categories = newCategories
        } else {
            categories = current.categories
        }
        return (categories: categories, channels: newChannels)
    }
}
