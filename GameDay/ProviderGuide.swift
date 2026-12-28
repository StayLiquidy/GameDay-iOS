import Foundation

struct ProviderGuideCache: Codable, Sendable {
    let providerID: String
    let fetchedAt: Date
    let programmes: [GuideProgramme]
}

enum ProviderGuidePolicy {
    static let maximumAge: TimeInterval = 12 * 3600
    static let failureRetryDelay: TimeInterval = 30 * 60

    static func isRefreshDue(fetchedAt: Date?, now: Date) -> Bool {
        guard let fetchedAt, fetchedAt <= now else { return true }
        return now.timeIntervalSince(fetchedAt) >= maximumAge
    }

    static func shouldRefresh(
        fetchedAt: Date?,
        lastFailureAt: Date?,
        isAutomatic: Bool,
        now: Date
    ) -> Bool {
        guard isAutomatic else { return true }
        guard isRefreshDue(fetchedAt: fetchedAt, now: now) else { return false }
        guard let lastFailureAt, lastFailureAt <= now else { return true }
        return now.timeIntervalSince(lastFailureAt) >= failureRetryDelay
    }
}

enum GuideProgrammeSelection {
    static func programmes(imported: [GuideProgramme], provider: [GuideProgramme]) -> [GuideProgramme] {
        imported.isEmpty ? provider : imported
    }
}

actor ProviderGuideStore {
    private let baseURL: URL
    private let session: URLSession?
    private var deletionGenerations: [String: Int] = [:]

    init(directory: URL? = nil, session: URLSession? = nil) {
        if let directory {
            baseURL = directory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            baseURL = appSupport.appendingPathComponent("GameDay/ProviderGuide", isDirectory: true)
        }
        self.session = session
    }

    func load(providerID: String) -> ProviderGuideCache? {
        guard let data = try? Data(contentsOf: cacheURL(for: providerID)) else { return nil }
        return try? JSONDecoder.providerGuideDecoder.decode(ProviderGuideCache.self, from: data)
    }

    func refresh(
        credentials: ProviderCredentials,
        providerID: String,
        channelIDs: Set<String>,
        allowsExpensiveNetwork: Bool
    ) async throws -> ProviderGuideCache {
        let generation = deletionGenerations[providerID, default: 0]
        let url = try credentials.guideURL()
        let session = self.session ?? makeSession(allowsExpensiveNetwork: allowsExpensiveNetwork)
        let (temporaryURL, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
            throw GuideError.downloadFailed
        }
        let programmes = try await Task.detached(priority: .userInitiated) {
            try XMLTVParser.parse(fileURL: temporaryURL, channelIDs: channelIDs)
        }.value
        guard deletionGenerations[providerID, default: 0] == generation else {
            throw CancellationError()
        }
        let cache = ProviderGuideCache(providerID: providerID, fetchedAt: Date(), programmes: programmes)
        try save(cache)
        return cache
    }

    func delete(providerID: String) {
        deletionGenerations[providerID, default: 0] += 1
        try? FileManager.default.removeItem(at: cacheURL(for: providerID))
    }

    private func makeSession(allowsExpensiveNetwork: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 180
        configuration.allowsExpensiveNetworkAccess = allowsExpensiveNetwork
        configuration.allowsConstrainedNetworkAccess = allowsExpensiveNetwork
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "GameDay/0.8 (iPhone; XMLTV Client)"]
        return URLSession(configuration: configuration)
    }

    private func cacheURL(for providerID: String) -> URL {
        baseURL.appendingPathComponent("\(providerID).json")
    }

    private func save(_ cache: ProviderGuideCache) throws {
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        try JSONEncoder.providerGuideEncoder
            .encode(cache)
            .write(to: cacheURL(for: cache.providerID), options: .atomic)
    }
}

private extension JSONEncoder {
    static var providerGuideEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var providerGuideDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
