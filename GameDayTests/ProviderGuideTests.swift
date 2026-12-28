import XCTest
@testable import GameDay

private final class ProviderGuideURLProtocol: URLProtocol {
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var responseData = Data()
    nonisolated(unsafe) static var requestedURLs: [URL] = []
    nonisolated(unsafe) static var delay: TimeInterval = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url {
            Self.requestedURLs.append(url)
        }
        if Self.delay > 0 {
            Thread.sleep(forTimeInterval: Self.delay)
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com")!,
            statusCode: Self.statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/xml"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if Self.statusCode >= 200 && Self.statusCode < 300 {
            client?.urlProtocol(self, didLoad: Self.responseData)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ProviderGuideTests: XCTestCase {
    private func xmltv(channel: String, description: String? = nil) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        let start = formatter.string(from: Date().addingTimeInterval(-3600))
        let stop = formatter.string(from: Date().addingTimeInterval(3600))
        let desc = description.map { "<desc>\($0)</desc>" } ?? ""
        let text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <programme start="\(start)" stop="\(stop)" channel="\(channel)">
            <title>NFL Football</title><sub-title>Ravens at Bengals</sub-title>\(desc)
          </programme>
        </tv>
        """
        return Data(text.utf8)
    }

    private func programme(channelID: String, title: String, start: Date) -> GuideProgramme {
        GuideProgramme(
            channelID: channelID,
            start: start,
            stop: start.addingTimeInterval(3600),
            title: title,
            subtitle: nil,
            description: nil,
            iconURL: nil
        )
    }

    func testGuideURL() throws {
        let credentials = try ProviderCredentials(host: "https://provider.example/live", username: "user", password: "pass")
        let url = try credentials.guideURL()
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.path, "/live/xmltv.php")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["username"], "user")
        XCTAssertEqual(query["password"], "pass")
        XCTAssertNil(query["action"])
    }

    func testChannelIDsMatchCaseInsensitively() throws {
        let upperAllowed = try XMLTVParser.parse(xmltv(channel: "espn.us"), channelIDs: ["ESPN.us"])
        XCTAssertEqual(upperAllowed.count, 1)
        XCTAssertEqual(upperAllowed.first?.title, "NFL Football")

        let lowerAllowed = try XMLTVParser.parse(xmltv(channel: "ESPN.us"), channelIDs: ["espn.us"])
        XCTAssertEqual(lowerAllowed.count, 1)
    }

    func testImportedGuideWinsOverProviderGuide() {
        let start = Date()
        let imported = programme(channelID: "espn.us", title: "Imported listing", start: start)
        let provider = programme(channelID: "espn.us", title: "Provider listing", start: start)
        XCTAssertEqual(
            GuideProgrammeSelection.programmes(imported: [imported], provider: [provider]).map(\.title),
            ["Imported listing"]
        )
        XCTAssertEqual(
            GuideProgrammeSelection.programmes(imported: [], provider: [provider]).map(\.title),
            ["Provider listing"]
        )
    }

    func testRefreshDueAfterTwelveHours() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(ProviderGuidePolicy.isRefreshDue(fetchedAt: now.addingTimeInterval(-(12 * 3600 - 1)), now: now))
        XCTAssertTrue(ProviderGuidePolicy.isRefreshDue(fetchedAt: now.addingTimeInterval(-12 * 3600), now: now))
        XCTAssertTrue(ProviderGuidePolicy.isRefreshDue(fetchedAt: nil, now: now))
        XCTAssertTrue(ProviderGuidePolicy.isRefreshDue(fetchedAt: now.addingTimeInterval(60), now: now))
        XCTAssertEqual(ProviderGuidePolicy.maximumAge, 12 * 3600)
    }

    func testAutomaticRefreshWaitsThirtyMinutesAfterFailure() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let staleFetch = now.addingTimeInterval(-13 * 3600)
        let recentFailure = now.addingTimeInterval(-(30 * 60 - 1))
        XCTAssertFalse(ProviderGuidePolicy.shouldRefresh(
            fetchedAt: staleFetch,
            lastFailureAt: recentFailure,
            isAutomatic: true,
            now: now
        ))
        XCTAssertTrue(ProviderGuidePolicy.shouldRefresh(
            fetchedAt: staleFetch,
            lastFailureAt: now.addingTimeInterval(-30 * 60),
            isAutomatic: true,
            now: now
        ))
        XCTAssertTrue(ProviderGuidePolicy.shouldRefresh(
            fetchedAt: staleFetch,
            lastFailureAt: nil,
            isAutomatic: true,
            now: now
        ))
        XCTAssertFalse(ProviderGuidePolicy.shouldRefresh(
            fetchedAt: now.addingTimeInterval(-3600),
            lastFailureAt: nil,
            isAutomatic: true,
            now: now
        ))
        XCTAssertTrue(ProviderGuidePolicy.shouldRefresh(
            fetchedAt: staleFetch,
            lastFailureAt: recentFailure,
            isAutomatic: false,
            now: now
        ))
        XCTAssertEqual(ProviderGuidePolicy.failureRetryDelay, 30 * 60)
    }

    func testDescriptionsAreTrimmedTo300Characters() throws {
        let longDescription = String(repeating: "a", count: 400)
        let programmes = try XMLTVParser.parse(
            xmltv(channel: "espn.us", description: longDescription),
            channelIDs: ["espn.us"]
        )
        let description = try XCTUnwrap(programmes.first?.description)
        XCTAssertEqual(description.count, 300)
        XCTAssertEqual(description, String(repeating: "a", count: 300))
    }

    func testStoreRefreshFiltersCaseInsensitivelyAndFailureKeepsOldCache() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-guide-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderGuideURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let store = ProviderGuideStore(directory: directory, session: session)
        let credentials = try ProviderCredentials(host: "https://provider.example", username: "user", password: "pass")

        ProviderGuideURLProtocol.statusCode = 200
        ProviderGuideURLProtocol.responseData = xmltv(channel: "espn.us")
        ProviderGuideURLProtocol.requestedURLs = []
        let first = try await store.refresh(
            credentials: credentials,
            providerID: "provider-1",
            channelIDs: ["ESPN.us", "other.us"],
            allowsExpensiveNetwork: false
        )
        XCTAssertEqual(first.programmes.count, 1)
        XCTAssertEqual(first.providerID, "provider-1")
        let requested = try XCTUnwrap(ProviderGuideURLProtocol.requestedURLs.first)
        XCTAssertEqual(requested.path, "/xmltv.php")

        ProviderGuideURLProtocol.statusCode = 500
        do {
            _ = try await store.refresh(
                credentials: credentials,
                providerID: "provider-1",
                channelIDs: ["espn.us"],
                allowsExpensiveNetwork: false
            )
            XCTFail("Expected refresh to fail")
        } catch {
            // The old cache is kept.
        }
        let kept = await store.load(providerID: "provider-1")
        XCTAssertEqual(kept?.programmes.map(\.title), ["NFL Football"])
        XCTAssertEqual(kept?.providerID, "provider-1")

        await store.delete(providerID: "provider-1")
        let deleted = await store.load(providerID: "provider-1")
        XCTAssertNil(deleted)
    }

    func testDeleteDuringRefreshLeavesNoCacheFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-guide-delete-tests-\(UUID().uuidString)", isDirectory: true)
        defer {
            ProviderGuideURLProtocol.delay = 0
            try? FileManager.default.removeItem(at: directory)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderGuideURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let store = ProviderGuideStore(directory: directory, session: session)
        let credentials = try ProviderCredentials(host: "https://provider.example", username: "user", password: "pass")
        ProviderGuideURLProtocol.statusCode = 200
        ProviderGuideURLProtocol.responseData = xmltv(channel: "espn.us")
        ProviderGuideURLProtocol.requestedURLs = []
        ProviderGuideURLProtocol.delay = 0.4
        let refresh = Task {
            try await store.refresh(
                credentials: credentials,
                providerID: "provider-delete",
                channelIDs: ["espn.us"],
                allowsExpensiveNetwork: false
            )
        }
        while ProviderGuideURLProtocol.requestedURLs.isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await store.delete(providerID: "provider-delete")
        do {
            _ = try await refresh.value
            XCTFail("Expected refresh to be discarded after delete")
        } catch {
            // The deleted refresh must not write its cache.
        }
        let loaded = await store.load(providerID: "provider-delete")
        XCTAssertNil(loaded)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        XCTAssertTrue(files.isEmpty)
    }
}
