import Foundation
import CryptoKit

enum PlaybackEngine: String, CaseIterable, Identifiable {
    case ksPlayer
    case avKit

    var id: String { rawValue }
    var title: String {
        switch self {
        case .ksPlayer: "KSPlayer (Metal)"
        case .avKit: "AVKit (Native)"
        }
    }
}

private struct CachedProviderCatalog: Codable, Sendable {
    let host: String
    let username: String
    let categories: [LiveCategory]
    let channels: [LiveChannel]
    let fetchedAt: Date?
}

private struct BuiltGuideIndexes: Sendable {
    let metadataByStreamID: [Int: GuideChannelMetadata]
    let programmesByChannelID: [String: [GuideProgramme]]
    let programmesByStreamID: [Int: [GuideProgramme]]
    let channelSearchIndex: [Int: String]
    let providerNamedStreamIDs: Set<Int>
}

private actor ProviderCatalogStore {
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        fileURL = base.appendingPathComponent("GameDay", isDirectory: true).appendingPathComponent("provider-catalog.json")
    }

    func load(for credentials: ProviderCredentials) -> CachedProviderCatalog? {
        guard let data = try? Data(contentsOf: fileURL),
              let catalog = try? JSONDecoder().decode(CachedProviderCatalog.self, from: data),
              catalog.host == credentials.host.absoluteString,
              catalog.username == credentials.username else { return nil }
        return catalog
    }

    func save(categories: [LiveCategory], channels: [LiveChannel], credentials: ProviderCredentials, fetchedAt: Date?) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let catalog = CachedProviderCatalog(
            host: credentials.host.absoluteString,
            username: credentials.username,
            categories: categories,
            channels: channels,
            fetchedAt: fetchedAt
        )
        try JSONEncoder().encode(catalog).write(to: fileURL, options: .atomic)
    }

    func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case connection
        case importing
        case ready
    }

    @Published var phase: Phase = .connection
    @Published var channels: [LiveChannel] = []
    @Published var categories: [LiveCategory] = []
    @Published var importMessage = "Checking provider details…"
    @Published var errorMessage: String?
    @Published var events: [SportsEvent] = []
    @Published var schedulesLoading = false
    @Published var scheduleError: String?
    @Published var lastScheduleRefresh: Date?
    @Published var disabledCategoryIDs = Set<String>()
    @Published var smartExcludedStreamIDs = Set<Int>()
    @Published var smartConfig = SmartSelectionConfig.default {
        didSet {
            persistSmartConfig()
        }
    }
    @Published private(set) var enabledChannelCount = 0
    @Published var scoresEnabled = true
    @Published var spoilerFree = false
    @Published var finishedGameVisibility = FinishedGameVisibility.threeHours
    @Published var preferBackup = true
    @Published var playbackEngine = PlaybackEngine.ksPlayer
    @Published var hardwareDecode = true
    @Published var asynchronousDecompression = true
    @Published var automaticDeinterlacing = false
    @Published var adaptiveFrameRate = true
    @Published var automaticPiP = true
    @Published var guideSources: [GuideSource] = []
    @Published var guideRefreshing = false
    @Published var guideStatusMessage: String?
    @Published var guideErrorMessage: String?
    @Published var providerGuideStatus = "Provider guide not loaded"
    @Published private(set) var catalogRefreshing = false
    @Published private(set) var catalogFetchedAt: Date?
    @Published private(set) var catalogRefreshError: String?
    @Published private(set) var feedMatches: [String: [MatchedFeed]] = [:]
    @Published var favorites: Set<FavoriteTeam> = [] {
        didSet { persistFavorites() }
    }

    private let keychain = KeychainStore(service: "com.gameday.ios.provider")
    private let catalogStore = ProviderCatalogStore()
    private let defaults: UserDefaults
    private let scheduleStore: ScheduleCacheStore
    private let scheduleClient = SportsScheduleClient()
    private let guideStore = GuideStore()
    private let providerGuideStore = ProviderGuideStore()
    private var providerGuideCache: ProviderGuideCache?
    private var providerGuideRefreshing = false
    private var credentials: ProviderCredentials?
    private var smartOverrideCategoryIDs = Set<String>()
    private var smartOverridesNeedInference = true
    private var previousSmartSelection: SmartSelectionUndo?
    private var restoreAttempted = false
    private var categoryNames: [String: String] = [:]
    private var channelCounts: [String: Int] = [:]
    private var guideCaches: [UUID: GuideCache] = [:]
    private var guideMetadataByStreamID: [Int: GuideChannelMetadata] = [:]
    private var guideProgrammesByChannelID: [String: [GuideProgramme]] = [:]
    private var programmesByStreamID: [Int: [GuideProgramme]] = [:]
    private var channelSearchIndex: [Int: String] = [:]
    private var guideProviderNamedStreamIDs = Set<Int>()
    private var guideIndexRevision = 0
    private var matchIndex: ChannelMatchIndex?
    private var matchIndexRevision = 0
    private var matchRebuildTask: Task<Void, Never>?
    private var finalObservedAt: [String: Date] = [:]
    private var liveStatusRefreshing = false
    private var scheduleCacheLoaded = false
    private var scheduleCacheLoadTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, scheduleStore: ScheduleCacheStore? = nil) {
        self.defaults = defaults
        self.scheduleStore = scheduleStore ?? ScheduleCacheStore(defaultsBox: ScheduleDefaultsBox(defaults))
        credentials = try? keychain.loadCredentials()
        if let data = defaults.data(forKey: "favoriteTeams"),
           let value = try? JSONDecoder().decode([FavoriteTeam].self, from: data) {
            favorites = Set(value)
        }
        disabledCategoryIDs = Set(defaults.stringArray(forKey: "disabledCategoryIDs") ?? [])
        smartExcludedStreamIDs = Set(defaults.array(forKey: "smartExcludedStreamIDs") as? [Int] ?? [])
        if defaults.object(forKey: "smartOverrideCategoryIDs") != nil {
            smartOverrideCategoryIDs = Set(defaults.stringArray(forKey: "smartOverrideCategoryIDs") ?? [])
            smartOverridesNeedInference = false
        }
        if !defaults.bool(forKey: "browserScoresDefaultV2") {
            defaults.set(true, forKey: "scoresEnabled")
            defaults.set(false, forKey: "spoilerFree")
            defaults.set(true, forKey: "browserScoresDefaultV2")
        }
        scoresEnabled = defaults.object(forKey: "scoresEnabled") as? Bool ?? true
        spoilerFree = defaults.object(forKey: "spoilerFree") as? Bool ?? false
        finishedGameVisibility = FinishedGameVisibility(rawValue: defaults.integer(forKey: "finishedGameVisibility")) ?? .threeHours
        if defaults.object(forKey: "finishedGameVisibility") == nil {
            finishedGameVisibility = .threeHours
        }
        if let data = defaults.data(forKey: "finalObservedAt"),
           let value = try? JSONDecoder().decode([String: Date].self, from: data) {
            finalObservedAt = value
        }
        preferBackup = defaults.object(forKey: "preferBackup") as? Bool ?? true
        playbackEngine = PlaybackEngine(rawValue: defaults.string(forKey: "playbackEngine") ?? "") ?? .ksPlayer
        hardwareDecode = defaults.object(forKey: "hardwareDecode") as? Bool ?? true
        asynchronousDecompression = defaults.object(forKey: "asynchronousDecompression") as? Bool ?? true
        // Reset the previously saved value because KSPlayer 2.3.4 can crash on
        // live MPEG-TS streams while automatic deinterlacing is enabled.
        automaticDeinterlacing = false
        defaults.set(false, forKey: "automaticDeinterlacing")
        adaptiveFrameRate = defaults.object(forKey: "adaptiveFrameRate") as? Bool ?? true
        automaticPiP = defaults.object(forKey: "automaticPiP") as? Bool ?? true
        smartConfig = Self.loadSmartConfig(defaults: defaults)
        if credentials != nil {
            phase = .importing
            importMessage = "Restoring your saved provider…"
        }
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--gameday-demo") {
            loadDemoData()
        }
#endif
        if !scheduleCacheLoaded {
            scheduleCacheLoadTask = Task { [weak self] in
                await self?.loadCachedSchedule()
            }
        }
    }

#if DEBUG
    /// An NFL Sunday with eight 1 PM games, for simulator screenshots. Every
    /// channel name is made up.
    private func loadDemoData() {
        let now = Date()
        let onePM = Calendar.current.nextDate(
            after: now, matching: DateComponents(hour: 13, minute: 0), matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(4 * 3600)

        func team(_ name: String, _ short: String, _ abbreviation: String) -> SportsTeam {
            SportsTeam(name: name, shortName: short, abbreviation: abbreviation)
        }
        // Home team first, as ESPN lists them.
        func game(
            _ id: String, _ away: SportsTeam, _ home: SportsTeam, _ sport: Sport, _ start: Date,
            _ network: String, state: String = "pre", status: String = "Scheduled", score: String? = nil
        ) -> SportsEvent {
            SportsEvent(
                id: id, title: "\(away.name) at \(home.name)", sport: sport, league: sport.rawValue,
                start: start, status: status, state: state, teams: [home, away],
                broadcasts: [network], score: score
            )
        }

        let buccaneers = team("Tampa Bay Buccaneers", "Buccaneers", "TB")
        let falcons = team("Atlanta Falcons", "Falcons", "ATL")
        let sunday: [(String, SportsTeam, SportsTeam, String)] = [
            ("demo-backups", buccaneers, falcons, "CBS"),
            ("demo-2", team("Los Angeles Chargers", "Chargers", "LAC"), team("Miami Dolphins", "Dolphins", "MIA"), "FOX"),
            ("demo-3", team("Arizona Cardinals", "Cardinals", "ARI"), team("New Orleans Saints", "Saints", "NO"), "FOX"),
            ("demo-likely", team("New England Patriots", "Patriots", "NE"), team("New York Jets", "Jets", "NYJ"), "CBS"),
            ("demo-5", team("Carolina Panthers", "Panthers", "CAR"), team("Pittsburgh Steelers", "Steelers", "PIT"), "FOX"),
            ("demo-6", team("Cleveland Browns", "Browns", "CLE"), team("Baltimore Ravens", "Ravens", "BAL"), "CBS"),
            ("demo-nofeed", team("Indianapolis Colts", "Colts", "IND"), team("Jacksonville Jaguars", "Jaguars", "JAX"), "CBS"),
            ("demo-8", team("Houston Texans", "Texans", "HOU"), team("Tennessee Titans", "Titans", "TEN"), "FOX")
        ]
        var demoEvents = sunday.map { game($0.0, $0.1, $0.2, .nfl, onePM, $0.3) }

        let lions = team("Detroit Lions", "Lions", "DET")
        demoEvents.append(game(
            "demo-favorite", lions, team("Chicago Bears", "Bears", "CHI"), .nfl,
            onePM.addingTimeInterval(3.5 * 3600), "FOX"
        ))
        demoEvents.append(game(
            "demo-live", team("Green Bay Packers", "Packers", "GB"), team("Minnesota Vikings", "Vikings", "MIN"),
            .nfl, now.addingTimeInterval(-2 * 3600), "NBC",
            state: "in", status: "8:42 - 3rd", score: "MIN 17 — GB 14"
        ))
        demoEvents.append(SportsEvent(
            id: "demo-ufc", title: "UFC 999: Sample vs. Example", sport: .ufc, league: "UFC",
            start: onePM.addingTimeInterval(9 * 3600), status: "Scheduled", state: "pre",
            teams: [], broadcasts: ["ESPN+"], score: nil
        ))
        demoEvents.append(game(
            "demo-later", team("Dallas Cowboys", "Cowboys", "DAL"), team("Washington Commanders", "Commanders", "WSH"),
            .nfl, now.addingTimeInterval(52 * 3600), "ESPN"
        ))
        let finished: [(SportsTeam, SportsTeam)] = [
            (team("Boston Celtics", "Celtics", "BOS"), team("New York Knicks", "Knicks", "NY")),
            (team("Miami Heat", "Heat", "MIA"), team("Orlando Magic", "Magic", "ORL")),
            (team("Denver Nuggets", "Nuggets", "DEN"), team("Utah Jazz", "Jazz", "UTA")),
            (team("Phoenix Suns", "Suns", "PHX"), team("Sacramento Kings", "Kings", "SAC")),
            (team("Dallas Mavericks", "Mavericks", "DAL"), team("Houston Rockets", "Rockets", "HOU")),
            (team("Toronto Raptors", "Raptors", "TOR"), team("Chicago Bulls", "Bulls", "CHI"))
        ]
        for (index, pair) in finished.enumerated() {
            let id = "demo-final-\(index)"
            demoEvents.append(game(
                id, pair.0, pair.1, .nba, now.addingTimeInterval(-4 * 3600), "NBA TV",
                state: "post", status: "Final", score: "\(pair.1.abbreviation) 110 — \(pair.0.abbreviation) 104"
            ))
            finalObservedAt[id] = now.addingTimeInterval(-600)
        }

        let names = [
            "Demo Gameday 01: Tampa Bay Buccaneers at Atlanta Falcons FHD",
            "Demo Sports Max: Buccaneers vs Falcons 4K",
            "Demo Extra: Tampa Bay Buccaneers @ Atlanta Falcons HD",
            "Demo Falcons Nation",
            "Demo Gameday 02: Los Angeles Chargers at Miami Dolphins HD",
            "Demo Gameday 03: Arizona Cardinals at New Orleans Saints HD",
            "Demo NFL TEAMS: CBS Jets (WDMO) New York NY",
            "Demo Gameday 05: Carolina Panthers at Pittsburgh Steelers HD",
            "Demo Gameday 06: Cleveland Browns at Baltimore Ravens FHD",
            "Demo Gameday 08: Houston Texans at Tennessee Titans HD",
            "Demo Gameday 09: Detroit Lions at Chicago Bears FHD",
            "Demo Gameday 10: Green Bay Packers at Minnesota Vikings FHD",
            "Demo Fight Night: UFC 999 Sample vs. Example HD",
            "Demo NFL TEAMS: CBS Falcons (WDMA) Atlanta GA"
        ]
        categories = [LiveCategory(id: "1", name: "Demo: NFL Sunday")]
        channels = names.enumerated().map { LiveChannel(streamID: $0.offset + 1, name: $0.element, categoryID: "1") }
        programmesByStreamID = [
            1: [GuideProgramme(
                channelID: "demo-1", start: now.addingTimeInterval(-1800), stop: now.addingTimeInterval(3600),
                title: "Sunday Kickoff Show", subtitle: nil, description: nil, iconURL: nil
            )]
        ]
        events = demoEvents
        favorites = [FavoriteTeam(sport: .nfl, name: lions.name)]
        applyCatalogSnapshot(CatalogSnapshot.build(categories: categories, channels: channels))
        catalogFetchedAt = now.addingTimeInterval(-12 * 60)
        providerGuideStatus = "Provider guide · 1,240 programmes · updated today"
        lastScheduleRefresh = now
        scheduleCacheLoaded = true
        phase = .ready
        scheduleFeedMatchesRebuild()
    }
#endif

    func loadCachedScheduleIfNeeded() async {
        if let task = scheduleCacheLoadTask {
            await task.value
        } else {
            await loadCachedSchedule()
        }
    }

    private func loadCachedSchedule() async {
        guard !scheduleCacheLoaded else { return }
        scheduleCacheLoaded = true
        let cached = await scheduleStore.load()
        guard !Task.isCancelled else { return }
        if events.isEmpty {
            events = cached.events
            if defaults.integer(forKey: "scheduleWindowVersion") < 2 {
                lastScheduleRefresh = nil
                defaults.set(2, forKey: "scheduleWindowVersion")
            } else {
                lastScheduleRefresh = cached.lastRefresh
            }
        } else if defaults.integer(forKey: "scheduleWindowVersion") < 2 {
            lastScheduleRefresh = nil
            defaults.set(2, forKey: "scheduleWindowVersion")
        }
        if !channels.isEmpty {
            scheduleFeedMatchesRebuild()
        }
    }

    var savedHost: String { credentials?.host.absoluteString ?? "" }
    var savedUsername: String { credentials?.username ?? "" }
    var hasSavedProvider: Bool { credentials != nil }
    var guideSummary: String {
        let enabled = guideSources.filter(\.enabled)
        guard !enabled.isEmpty else { return "Not configured" }
        let matched = enabled.reduce(0) { $0 + $1.matchedChannelCount }
        return "\(enabled.count) source\(enabled.count == 1 ? "" : "s") · \(matched.formatted()) matches"
    }

    func restoreProviderIfNeeded() async {
        await loadCachedScheduleIfNeeded()
        guard !restoreAttempted, let credentials else { return }
        restoreAttempted = true
        phase = .importing
        importMessage = "Restoring your saved provider…"

        if let catalog = await catalogStore.load(for: credentials), !catalog.channels.isEmpty {
            let snapshot = await Task.detached(priority: .userInitiated) {
                CatalogSnapshot.build(categories: catalog.categories, channels: catalog.channels)
            }.value
            guard credentials == self.credentials else { return }
            applyCatalogSnapshot(snapshot)
            catalogFetchedAt = catalog.fetchedAt
            await inferSmartOverridesIfNeeded()
            guard credentials == self.credentials else { return }
            phase = .ready
            scheduleFeedMatchesRebuild()
            Task {
                await loadGuideState()
                await refreshGuidesIfNeeded()
            }
            Task { await refreshSchedules() }
            Task { await refreshCatalog() }
            return
        }

        await importProvider(credentials, saveCredentials: false)
    }

    func retrySavedProvider() async {
        guard let credentials else { return }
        await importProvider(credentials, saveCredentials: false)
    }

    func connect(host: String, username: String, password: String) async {
        errorMessage = nil
        do {
            let credentials = try ProviderCredentials(host: host, username: username, password: password)
            await importProvider(credentials, saveCredentials: true)
        } catch {
            errorMessage = ProviderError.userMessage(for: error)
            phase = .connection
        }
    }

    private func importProvider(_ credentials: ProviderCredentials, saveCredentials: Bool) async {
        errorMessage = nil
        phase = .importing
        importMessage = "Validating your subscription…"
        do {
            let client = XtreamProviderClient(credentials: credentials)
            try await client.validateAccount()
            importMessage = "Importing categories…"
            let importedCategories = (try? await client.fetchCategories()) ?? []
            importMessage = "Importing live channels…"
            let importedChannels = try await client.fetchLiveChannels()
            let fetchedAt = Date()
            let snapshot = await Task.detached(priority: .userInitiated) {
                CatalogSnapshot.build(categories: importedCategories, channels: importedChannels)
            }.value
            await inferSmartOverridesIfNeeded()
            if saveCredentials { try keychain.save(credentials) }
            self.credentials = credentials
            importMessage = "Saving your lineup…"
            try await catalogStore.save(
                categories: snapshot.categories,
                channels: snapshot.channels,
                credentials: credentials,
                fetchedAt: fetchedAt
            )
            guard await installCatalogSnapshot(
                snapshot,
                fetchedAt: fetchedAt,
                credentials: credentials
            ) else { return }
            phase = .ready
            Task {
                await loadGuideState()
                await refreshGuidesIfNeeded()
            }
            Task { await refreshSchedules(force: true) }
        } catch {
            errorMessage = ProviderError.userMessage(for: error)
            phase = .connection
        }
    }

    func refreshCatalog(force: Bool = false) async {
        guard !catalogRefreshing, let captured = credentials, phase == .ready else { return }
        if !force, !CatalogRefreshPolicy.isStale(fetchedAt: catalogFetchedAt, now: Date()) { return }
        catalogRefreshing = true
        catalogRefreshError = nil
        defer { catalogRefreshing = false }
        await inferSmartOverridesIfNeeded()
        guard credentials == captured else { return }

        let client = XtreamProviderClient(credentials: captured)
        let newCategories: [LiveCategory]?
        let newChannels: [LiveChannel]
        do {
            newCategories = try? await client.fetchCategories()
            newChannels = try await client.fetchLiveChannels()
        } catch {
            guard credentials == captured else { return }
            catalogRefreshError = ProviderError.userMessage(for: error)
            return
        }
        guard credentials == captured else { return }

        let current = (categories: categories, channels: channels)
        guard let accepted = CatalogMerge.accept(
            newCategories: newCategories,
            newChannels: newChannels,
            current: current
        ) else {
            catalogRefreshError = "The provider returned an empty channel list. Keeping your current lineup."
            return
        }
        let snapshot = await Task.detached(priority: .userInitiated) {
            CatalogSnapshot.build(categories: accepted.categories, channels: accepted.channels)
        }.value
        guard credentials == captured else { return }
        let fetchedAt = Date()
        try? await catalogStore.save(
            categories: snapshot.categories,
            channels: snapshot.channels,
            credentials: captured,
            fetchedAt: fetchedAt
        )
        guard await installCatalogSnapshot(
            snapshot,
            fetchedAt: fetchedAt,
            credentials: captured
        ) else { return }
        await rebuildGuideIndexes()
        await refreshProviderGuideIfNeeded()
    }

    func installCatalogSnapshot(
        _ snapshot: CatalogSnapshot,
        fetchedAt: Date,
        credentials expectedCredentials: ProviderCredentials? = nil
    ) async -> Bool {
        var usedInput = SmartSelectionRefresh.input(for: smartSelectionState)
        var recomputedSmartExcluded = await recomputeSmartExclusions(for: snapshot, input: usedInput)
        while SmartSelectionRefresh.shouldRecompute(
            current: SmartSelectionRefresh.input(for: smartSelectionState),
            computedFor: usedInput
        ) {
            if let expectedCredentials, credentials != expectedCredentials { return false }
            usedInput = SmartSelectionRefresh.input(for: smartSelectionState)
            recomputedSmartExcluded = await recomputeSmartExclusions(for: snapshot, input: usedInput)
        }
        if let expectedCredentials, credentials != expectedCredentials { return false }
        applyCatalogSnapshot(snapshot)
        if let recomputedSmartExcluded {
            smartExcludedStreamIDs = recomputedSmartExcluded
            persistLineupPreferences()
            rebuildEnabledChannelCount()
        }
        catalogFetchedAt = fetchedAt
        catalogRefreshError = nil
        scheduleFeedMatchesRebuild()
        return true
    }

#if DEBUG
    /// `--gameday-demo-stream=<url>` overrides feed URLs while demo data is loaded.
    private static let demoStreamURL: URL? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--gameday-demo") else { return nil }
        let prefix = "--gameday-demo-stream="
        return arguments.first { $0.hasPrefix(prefix) }
            .flatMap { URL(string: String($0.dropFirst(prefix.count))) }
    }()
#endif

    func streamURL(for channel: LiveChannel) -> URL? {
#if DEBUG
        if let demoStreamURL = Self.demoStreamURL { return demoStreamURL }
#endif
        return credentials?.liveStreamURL(streamID: channel.streamID, extension: channel.containerExtension)
    }

    func categoryName(for channel: LiveChannel) -> String {
        categoryNames[channel.categoryID ?? ""] ?? "Unsorted"
    }

    func displayName(for channel: LiveChannel) -> String {
        let now = Date()
        let label = ChannelLabelParser.parse(channel.name, labelUpdatedAt: channel.labelUpdatedAt, now: now)
        if let slotName = label.slotDisplayName(labelUpdatedAt: channel.labelUpdatedAt, now: now) {
            return slotName
        }
        if guideProviderNamedStreamIDs.contains(channel.streamID) { return channel.name }
        return guideMetadataByStreamID[channel.streamID].flatMap { $0.name.nonEmpty } ?? channel.name
    }

    func displayCategory(for channel: LiveChannel) -> String {
        guideMetadataByStreamID[channel.streamID]?.groupTitle.flatMap { $0.nonEmpty } ?? categoryName(for: channel)
    }

    func logoURL(for channel: LiveChannel) -> URL? {
        guideMetadataByStreamID[channel.streamID]?.logoURL.flatMap(URL.init(string:))
    }

    func currentProgramme(for channel: LiveChannel, at date: Date = Date()) -> GuideProgramme? {
        programmes(for: channel).first { $0.start <= date && $0.stop > date }
    }

    func nextProgramme(for channel: LiveChannel, after date: Date = Date()) -> GuideProgramme? {
        programmes(for: channel).first { $0.start > date }
    }

    func channelMatchesSearch(_ channel: LiveChannel, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        if let indexed = channelSearchIndex[channel.id] { return indexed.contains(normalizedQuery) }
        return SportsText.normalize("\(channel.name) \(categoryName(for: channel))").contains(normalizedQuery)
    }

    func channelCount(in categoryID: String) -> Int { channelCounts[categoryID, default: 0] }

    func isChannelEnabled(_ channel: LiveChannel) -> Bool {
        !disabledCategoryIDs.contains(channel.categoryID ?? "") && !smartExcludedStreamIDs.contains(channel.id)
    }

    func setCategory(_ categoryID: String, enabled: Bool) {
        if enabled {
            disabledCategoryIDs.remove(categoryID)
            let categoryStreamIDs = Set(channels.lazy.filter { $0.categoryID == categoryID }.map(\.id))
            smartExcludedStreamIDs.subtract(categoryStreamIDs)
            smartOverrideCategoryIDs.insert(categoryID)
        } else {
            disabledCategoryIDs.insert(categoryID)
        }
        persistLineupPreferences()
        rebuildEnabledChannelCount()
        scheduleFeedMatchesRebuild()
    }

    func setAllCategories(enabled: Bool) {
        disabledCategoryIDs = enabled ? [] : Set(categories.map(\.id))
        persistLineupPreferences()
        rebuildEnabledChannelCount()
        scheduleFeedMatchesRebuild()
    }

    func toggleFavorite(_ favorite: FavoriteTeam) {
        if favorites.contains(favorite) {
            favorites.remove(favorite)
        } else {
            favorites.insert(favorite)
        }
        persistFavorites()
    }

    func isFavorite(_ favorite: FavoriteTeam) -> Bool {
        favorites.contains(favorite)
    }

    private func persistFavorites() {
        let sorted = favorites.sorted { left, right in
            if left.sport.rawValue != right.sport.rawValue {
                return left.sport.rawValue < right.sport.rawValue
            }
            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }
        defaults.set(try? JSONEncoder().encode(sorted), forKey: "favoriteTeams")
    }

    func previewSmartSelection(_ config: SmartSelectionConfig) async -> SmartSelectionResult {
        let channels = channels
        let categories = categories
        return await Task.detached(priority: .userInitiated) {
            SportsClassifier.preview(channels: channels, categories: categories, config: config)
        }.value
    }

    var canUndoSmartSelection: Bool { previousSmartSelection != nil }

    func applySmartSelection(_ result: SmartSelectionResult) {
        let transition = SmartSelectionStateTransitions.apply(result, to: smartSelectionState)
        previousSmartSelection = transition.undo
        smartSelectionState = transition.state
        persistLineupPreferences()
        rebuildEnabledChannelCount()
        scheduleFeedMatchesRebuild()
    }

    func undoSmartSelection() {
        guard let undo = previousSmartSelection else { return }
        smartSelectionState = SmartSelectionStateTransitions.undo(undo)
        previousSmartSelection = nil
        persistLineupPreferences()
        rebuildEnabledChannelCount()
        scheduleFeedMatchesRebuild()
    }

    private var smartSelectionState: SmartSelectionState {
        get {
            SmartSelectionState(
                excludedStreamIDs: smartExcludedStreamIDs,
                overrideCategoryIDs: smartOverrideCategoryIDs,
                config: smartConfig
            )
        }
        set {
            smartExcludedStreamIDs = newValue.excludedStreamIDs
            smartOverrideCategoryIDs = newValue.overrideCategoryIDs
            smartConfig = newValue.config
        }
    }

    func matchedFeeds(for event: SportsEvent) async -> [MatchedFeed] {
        while feedMatches[event.id] == nil {
            guard let task = matchRebuildTask else { break }
            let revision = matchIndexRevision
            await task.value
            if matchIndexRevision == revision { break }
        }
        if let cached = feedMatches[event.id] { return cached }
        guard let index = matchIndex else { return [] }
        let allEvents = events
        let preferred = smartConfig.countries
        return await Task.detached(priority: .userInitiated) {
            index.feeds(for: event, among: allEvents, preferredCountries: preferred)
        }.value
    }

    private func scheduleFeedMatchesRebuild() {
        matchIndexRevision &+= 1
        let revision = matchIndexRevision
        let channelsSnapshot = channels
        let categoriesSnapshot = categories
        let categoryNamesSnapshot = categoryNames
        let guideMetadataSnapshot = guideMetadataByStreamID
        let programmesByStreamSnapshot = programmesByStreamID
        let providerNamedSnapshot = guideProviderNamedStreamIDs
        let disabledSnapshot = disabledCategoryIDs
        let smartExcludedSnapshot = smartExcludedStreamIDs
        let eventsSnapshot = events
        let preferredSnapshot = smartConfig.countries
        let now = Date()
        let visible = visibleEvents(at: now)
        let feedEventIDs = Set(visible.filter {
            $0.isLive || ($0.start >= now && $0.start <= now.addingTimeInterval(24 * 3600))
        }.map(\.id))

        matchRebuildTask?.cancel()
        let task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                let enabled = channelsSnapshot.filter {
                    !disabledSnapshot.contains($0.categoryID ?? "") && !smartExcludedSnapshot.contains($0.id)
                }
                var matchChannels: [MatchChannel] = []
                matchChannels.reserveCapacity(enabled.count)
                var programmesByStream: [Int: [GuideProgramme]] = [:]
                for channel in enabled {
                    let metadata = guideMetadataSnapshot[channel.id]
                    let categoryID = channel.categoryID ?? ""
                    let providerCategory = categoryNamesSnapshot[categoryID] ?? "Unsorted"
                    let categoryName = (metadata?.groupTitle ?? "").nonEmpty ?? providerCategory
                    let rawGuideTitle = providerNamedSnapshot.contains(channel.id) ? "" : (metadata?.name ?? "")
                    let guideTitle = rawGuideTitle.nonEmpty
                    matchChannels.append(MatchChannel(
                        channel: channel,
                        categoryName: categoryName,
                        guideTitle: guideTitle
                    ))
                    if let programmes = programmesByStreamSnapshot[channel.id] {
                        programmesByStream[channel.id] = programmes
                    }
                }
                let index = ChannelMatchIndex(
                    channels: matchChannels,
                    programmes: programmesByStream,
                    now: now
                )
                var matches: [String: [MatchedFeed]] = [:]
                matches.reserveCapacity(feedEventIDs.count)
                for event in eventsSnapshot where feedEventIDs.contains(event.id) {
                    matches[event.id] = index.feeds(
                        for: event,
                        among: eventsSnapshot,
                        preferredCountries: preferredSnapshot
                    )
                }
                return (index, matches)
            }.value
            guard !Task.isCancelled else { return }
            guard let self, self.matchIndexRevision == revision else { return }
            self.matchIndex = result.0
            self.feedMatches = result.1
        }
        matchRebuildTask = task
    }

    func importGuideFile(_ url: URL) async {
        guideErrorMessage = nil
        guideStatusMessage = "Importing playlist…"
        guideRefreshing = true
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
            guideRefreshing = false
        }
        do {
            guard let providerID = currentProviderID else { throw GuideError.invalidPlaylist }
            let data = try Data(contentsOf: url)
            let result = try await guideStore.importLocal(
                data: data,
                fileName: url.lastPathComponent,
                providerID: providerID,
                existingStreamIDs: Set(channels.map(\.id))
            )
            install(result)
            await rebuildGuideIndexes()
            guideStatusMessage = "Imported \(result.source.channelCount.formatted()) curated channels and \(result.source.programmeCount.formatted()) schedule entries."
        } catch {
            guideErrorMessage = error.localizedDescription
            guideStatusMessage = nil
        }
    }

    func addRemoteGuide(url: String, name: String) async -> Bool {
        guideErrorMessage = nil
        guideStatusMessage = "Downloading playlist…"
        guideRefreshing = true
        defer { guideRefreshing = false }
        do {
            guard let providerID = currentProviderID else { throw GuideError.invalidPlaylist }
            let result = try await guideStore.addRemote(
                urlString: url,
                name: name,
                providerID: providerID,
                existingStreamIDs: Set(channels.map(\.id))
            )
            install(result)
            await rebuildGuideIndexes()
            guideStatusMessage = "Added an auto-updating guide with \(result.source.matchedChannelCount.formatted()) provider matches."
            return true
        } catch {
            guideErrorMessage = error.localizedDescription
            guideStatusMessage = nil
            return false
        }
    }

    func refreshGuides(force: Bool = true) async {
        guard !guideRefreshing, !guideSources.isEmpty else { return }
        guideRefreshing = true
        guideErrorMessage = nil
        guideStatusMessage = "Refreshing guide sources…"
        defer { guideRefreshing = false }
        var failures: [String] = []
        for source in guideSources {
            guard source.enabled else { continue }
            if !force, let last = source.lastGuideRefresh ?? source.lastPlaylistRefresh,
               Date().timeIntervalSince(last) < 6 * 3600 { continue }
            do {
                let result = try await guideStore.refresh(source, existingStreamIDs: Set(channels.map(\.id)))
                install(result)
                if let message = result.source.errorMessage { failures.append(message) }
            } catch {
                failures.append("\(source.name): \(error.localizedDescription)")
            }
        }
        await rebuildGuideIndexes()
        if failures.isEmpty {
            guideStatusMessage = "Guide sources are up to date."
        } else {
            guideStatusMessage = "Guide refresh completed with some warnings."
            guideErrorMessage = failures.joined(separator: "\n")
        }
    }

    func refreshGuide(_ source: GuideSource) async {
        guard !guideRefreshing else { return }
        guideRefreshing = true
        guideErrorMessage = nil
        guideStatusMessage = "Refreshing \(source.name)…"
        defer { guideRefreshing = false }
        do {
            let result = try await guideStore.refresh(source, existingStreamIDs: Set(channels.map(\.id)))
            install(result)
            await rebuildGuideIndexes()
            guideStatusMessage = "\(source.name) is up to date."
            guideErrorMessage = result.source.errorMessage
        } catch {
            guideStatusMessage = nil
            guideErrorMessage = error.localizedDescription
        }
    }

    func refreshGuidesIfNeeded() async {
        await refreshGuides(force: false)
        await refreshProviderGuideIfNeeded()
    }

    func refreshProviderGuideIfNeeded() async {
        guard let credentials, let providerID = currentProviderID else { return }
        let now = Date()
        guard ProviderGuidePolicy.shouldRefresh(
            fetchedAt: providerGuideCache?.fetchedAt,
            lastFailureAt: providerGuideLastFailureAt(providerID: providerID),
            isAutomatic: true,
            now: now
        ) else { return }
        await refreshProviderGuide(credentials: credentials, providerID: providerID, allowsExpensiveNetwork: false)
    }

    func refreshProviderGuide() async {
        guard let credentials, let providerID = currentProviderID else { return }
        guard ProviderGuidePolicy.shouldRefresh(
            fetchedAt: providerGuideCache?.fetchedAt,
            lastFailureAt: providerGuideLastFailureAt(providerID: providerID),
            isAutomatic: false,
            now: Date()
        ) else { return }
        await refreshProviderGuide(credentials: credentials, providerID: providerID, allowsExpensiveNetwork: true)
    }

    private func providerGuideFailureKey(for providerID: String) -> String {
        "providerGuideLastFailureAt.\(providerID)"
    }

    private func providerGuideLastFailureAt(providerID: String) -> Date? {
        guard let interval = defaults.object(forKey: providerGuideFailureKey(for: providerID)) as? Double else {
            return nil
        }
        return Date(timeIntervalSince1970: interval)
    }

    private func setProviderGuideLastFailureAt(_ date: Date?, providerID: String) {
        let key = providerGuideFailureKey(for: providerID)
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func refreshProviderGuide(
        credentials captured: ProviderCredentials,
        providerID: String,
        allowsExpensiveNetwork: Bool
    ) async {
        guard !providerGuideRefreshing else { return }
        guard credentials == captured, currentProviderID == providerID else { return }
        let channelIDs = Set(channels.lazy.filter { self.isChannelEnabled($0) }.compactMap { channel -> String? in
            guard let id = channel.epgChannelID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return nil
            }
            return id
        })
        guard !channelIDs.isEmpty else {
            if providerGuideCache == nil { providerGuideStatus = "Provider guide has no channel IDs" }
            return
        }
        providerGuideRefreshing = true
        providerGuideStatus = "Refreshing provider guide…"
        defer { providerGuideRefreshing = false }
        do {
            let cache = try await providerGuideStore.refresh(
                credentials: captured,
                providerID: providerID,
                channelIDs: channelIDs,
                allowsExpensiveNetwork: allowsExpensiveNetwork
            )
            guard credentials == self.credentials, currentProviderID == providerID else {
                if self.credentials == nil {
                    await providerGuideStore.delete(providerID: providerID)
                }
                return
            }
            providerGuideCache = cache
            setProviderGuideLastFailureAt(nil, providerID: providerID)
            updateProviderGuideStatus()
            await rebuildGuideIndexes()
        } catch {
            guard credentials == self.credentials, currentProviderID == providerID else {
                if self.credentials == nil {
                    await providerGuideStore.delete(providerID: providerID)
                }
                return
            }
            setProviderGuideLastFailureAt(Date(), providerID: providerID)
            if let cache = providerGuideCache {
                providerGuideStatus = "Provider guide kept from \(Self.providerGuideDateFormatter.string(from: cache.fetchedAt)) · refresh failed"
            } else {
                providerGuideStatus = "Provider guide unavailable"
            }
        }
    }

    private func updateProviderGuideStatus() {
        guard let cache = providerGuideCache else {
            providerGuideStatus = "Provider guide not loaded"
            return
        }
        providerGuideStatus = "Provider guide · \(cache.programmes.count.formatted()) programmes · \(Self.providerGuideDateFormatter.string(from: cache.fetchedAt))"
    }

    private static let providerGuideDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    func setGuideSource(_ source: GuideSource, enabled: Bool) async {
        do {
            let updated = try await guideStore.setEnabled(enabled, source: source)
            if let index = guideSources.firstIndex(where: { $0.id == source.id }) { guideSources[index] = updated }
            await rebuildGuideIndexes()
        } catch { guideErrorMessage = error.localizedDescription }
    }

    func moveGuideSources(from offsets: IndexSet, to destination: Int) {
        guideSources.move(fromOffsets: offsets, toOffset: destination)
        let reordered = guideSources
        Task {
            do {
                guideSources = try await guideStore.saveOrder(reordered)
                await rebuildGuideIndexes()
            } catch { guideErrorMessage = error.localizedDescription }
        }
    }

    func deleteGuideSources(at offsets: IndexSet) {
        let removed = offsets.map { guideSources[$0] }
        guideSources.remove(atOffsets: offsets)
        for source in removed {
            guideCaches[source.id] = nil
            Task { try? await guideStore.delete(source) }
        }
        guideIndexRevision &+= 1
        Task { await rebuildGuideIndexes() }
    }

    func refreshSchedules(force: Bool = false) async {
        if schedulesLoading { return }
        if !force, let lastScheduleRefresh, Date().timeIntervalSince(lastScheduleRefresh) < 6 * 3600, !events.isEmpty { return }
        schedulesLoading = true
        scheduleError = nil
        let refreshed = await scheduleClient.fetchEvents()
        schedulesLoading = false
        guard !refreshed.isEmpty else {
            if events.isEmpty { scheduleError = "Schedules are temporarily unavailable. Pull to refresh and try again." }
            return
        }
        let now = Date()
        finalObservedAt = FinishedGameFilter.updateObservations(
            previous: events, refreshed: refreshed, existing: finalObservedAt, now: now
        )
        events = refreshed
        lastScheduleRefresh = now
        await scheduleStore.save(events: refreshed, lastRefresh: lastScheduleRefresh)
        saveFinalObservations()
        scheduleFeedMatchesRebuild()
    }

    func refreshLiveStatuses() async {
        guard !liveStatusRefreshing else { return }
        liveStatusRefreshing = true
        let current = await scheduleClient.fetchCurrentEvents()
        liveStatusRefreshing = false
        guard !current.isEmpty else { return }

        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var merged = events.map { currentByID[$0.id] ?? $0 }
        let knownIDs = Set(merged.map(\.id))
        merged.append(contentsOf: current.filter { !knownIDs.contains($0.id) })
        merged.sort { $0.start < $1.start }
        finalObservedAt = FinishedGameFilter.updateObservations(
            previous: events, refreshed: merged, existing: finalObservedAt, now: Date()
        )
        events = merged
        await scheduleStore.save(events: merged, lastRefresh: lastScheduleRefresh)
        saveFinalObservations()
        scheduleFeedMatchesRebuild()
    }

    func visibleEvents(at date: Date = Date()) -> [SportsEvent] {
        FinishedGameFilter.visible(
            events, observations: finalObservedAt, retention: finishedGameVisibility, now: date
        )
    }

    func gameSections(now: Date = Date(), calendar: Calendar = .current) -> [GameSection] {
        GameSections.build(
            events: visibleEvents(at: now),
            favorites: favorites,
            matches: feedMatches,
            now: now,
            calendar: calendar
        )
    }

    func setFinishedGameVisibility(_ value: FinishedGameVisibility) {
        finishedGameVisibility = value
        defaults.set(value.rawValue, forKey: "finishedGameVisibility")
    }

    private func saveFinalObservations() {
        defaults.set(try? JSONEncoder().encode(finalObservedAt), forKey: "finalObservedAt")
    }

    func setScoresEnabled(_ enabled: Bool) {
        scoresEnabled = enabled
        defaults.set(enabled, forKey: "scoresEnabled")
        if enabled { Task { await refreshSchedules(force: true) } }
    }

    func setSpoilerFree(_ enabled: Bool) {
        spoilerFree = enabled
        defaults.set(enabled, forKey: "spoilerFree")
    }

    func setPreferBackup(_ enabled: Bool) {
        preferBackup = enabled
        defaults.set(enabled, forKey: "preferBackup")
    }

    func setPlaybackEngine(_ engine: PlaybackEngine) {
        playbackEngine = engine
        defaults.set(engine.rawValue, forKey: "playbackEngine")
    }

    func setHardwareDecode(_ enabled: Bool) {
        hardwareDecode = enabled
        defaults.set(enabled, forKey: "hardwareDecode")
    }

    func setAsynchronousDecompression(_ enabled: Bool) {
        asynchronousDecompression = enabled
        defaults.set(enabled, forKey: "asynchronousDecompression")
    }

    func setAutomaticDeinterlacing(_ enabled: Bool) {
        automaticDeinterlacing = false
        defaults.set(false, forKey: "automaticDeinterlacing")
    }

    func setAdaptiveFrameRate(_ enabled: Bool) {
        adaptiveFrameRate = enabled
        defaults.set(enabled, forKey: "adaptiveFrameRate")
    }

    func setAutomaticPiP(_ enabled: Bool) {
        automaticPiP = enabled
        defaults.set(enabled, forKey: "automaticPiP")
    }

    func disconnect() {
        let guideProviderID = currentProviderID
        try? keychain.deleteCredentials()
        Task { await catalogStore.delete() }
        if let guideProviderID {
            setProviderGuideLastFailureAt(nil, providerID: guideProviderID)
            Task { await providerGuideStore.delete(providerID: guideProviderID) }
        }
        credentials = nil
        channels = []
        categories = []
        events = []
        guideSources = []
        guideCaches = [:]
        guideMetadataByStreamID = [:]
        guideProgrammesByChannelID = [:]
        programmesByStreamID = [:]
        providerGuideCache = nil
        providerGuideStatus = "Provider guide not loaded"
        channelSearchIndex = [:]
        guideProviderNamedStreamIDs = []
        guideIndexRevision &+= 1
        matchIndexRevision &+= 1
        matchRebuildTask?.cancel()
        matchRebuildTask = nil
        matchIndex = nil
        feedMatches = [:]
        catalogFetchedAt = nil
        catalogRefreshError = nil
        errorMessage = nil
        restoreAttempted = false
        phase = .connection
    }

    private static let smartConfigMigrationKey = "smartConfigSportsVersion"
    private static let newSmartSports: Set<Sport> = [.ncaab, .ufc]

    private static func loadSmartConfig(defaults: UserDefaults) -> SmartSelectionConfig {
        let savedData = defaults.data(forKey: "smartConfig")
        let decoded = savedData.flatMap { try? JSONDecoder().decode(SmartSelectionConfig.self, from: $0) } ?? .default
        guard defaults.integer(forKey: smartConfigMigrationKey) < 1 else {
            return decoded
        }
        if savedData != nil {
            var migrated = decoded
            if !newSmartSports.isSubset(of: migrated.sports) {
                migrated.sports.formUnion(newSmartSports)
                defaults.set(try? JSONEncoder().encode(migrated), forKey: "smartConfig")
            }
            defaults.set(1, forKey: smartConfigMigrationKey)
            return migrated
        }
        return decoded
    }

    private func persistSmartConfig() {
        defaults.set(try? JSONEncoder().encode(smartConfig), forKey: "smartConfig")
        if !Self.newSmartSports.isSubset(of: smartConfig.sports) {
            defaults.set(1, forKey: Self.smartConfigMigrationKey)
        }
    }

    private func persistLineupPreferences() {
        defaults.set(Array(disabledCategoryIDs), forKey: "disabledCategoryIDs")
        defaults.set(Array(smartExcludedStreamIDs), forKey: "smartExcludedStreamIDs")
        defaults.set(Array(smartOverrideCategoryIDs).sorted(), forKey: "smartOverrideCategoryIDs")
        persistSmartConfig()
    }

    private func recomputeSmartExclusions(
        for snapshot: CatalogSnapshot,
        input: SmartSelectionRefresh.Input
    ) async -> Set<Int>? {
        await Task.detached(priority: .userInitiated) {
            SmartSelectionRefresh.exclusions(
                channels: snapshot.channels,
                categories: snapshot.categories,
                input: input
            )
        }.value
    }

    private func inferSmartOverridesIfNeeded() async {
        guard smartOverridesNeedInference else { return }
        let channels = channels
        let categories = categories
        let excluded = smartExcludedStreamIDs
        let config = smartConfig
        let overrides = await Task.detached(priority: .userInitiated) {
            SmartSelectionRefresh.inferredOverrides(
                excluded: excluded,
                channels: channels,
                categories: categories,
                config: config
            )
        }.value
        guard smartOverridesNeedInference else { return }
        smartOverrideCategoryIDs = overrides
        smartOverridesNeedInference = false
        persistLineupPreferences()
    }

    private func applyCatalogSnapshot(_ snapshot: CatalogSnapshot) {
        categories = snapshot.categories
        channels = snapshot.channels
        categoryNames = snapshot.categoryNames
        channelCounts = snapshot.channelCounts
        channelSearchIndex = snapshot.searchIndex
        rebuildEnabledChannelCount()
    }

    private func rebuildEnabledChannelCount() {
        enabledChannelCount = channels.lazy.filter { self.isChannelEnabled($0) }.count
    }

    private var currentProviderID: String? {
        guard let credentials else { return nil }
        let value = "\(credentials.host.absoluteString.lowercased())|\(credentials.username.lowercased())"
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func loadGuideState() async {
        guard let providerID = currentProviderID else { return }
        let loaded = await guideStore.load(providerID: providerID)
        guideSources = loaded.0
        guideCaches = Dictionary(uniqueKeysWithValues: loaded.1.map { ($0.sourceID, $0) })
        providerGuideCache = await providerGuideStore.load(providerID: providerID)
        updateProviderGuideStatus()
        await rebuildGuideIndexes()
    }

    private func install(_ result: GuideRefreshResult) {
        if let index = guideSources.firstIndex(where: { $0.id == result.source.id }) { guideSources[index] = result.source }
        else { guideSources.append(result.source) }
        guideSources.sort { $0.priority < $1.priority }
        guideCaches[result.source.id] = result.cache
    }

    private func programmes(for channel: LiveChannel) -> [GuideProgramme] {
        programmesByStreamID[channel.streamID] ?? []
    }

    private func rebuildGuideIndexes() async {
        guideIndexRevision &+= 1
        let revision = guideIndexRevision
        let sources = guideSources
        let caches = guideCaches
        let channels = channels
        let categoryNames = categoryNames
        let providerCache = providerGuideCache

        let built = await Task.detached(priority: .userInitiated) {
            var metadata: [Int: GuideChannelMetadata] = [:]
            var programmes: [String: [GuideProgramme]] = [:]
            for source in sources.sorted(by: { $0.priority < $1.priority }) where source.enabled {
                guard let cache = caches[source.id] else { continue }
                for channel in cache.channels where metadata[channel.streamID] == nil {
                    metadata[channel.streamID] = channel
                }
                for programme in cache.programmes {
                    programmes[programme.channelID, default: []].append(programme)
                }
            }
            for key in Array(programmes.keys) {
                var seen = Set<String>()
                programmes[key] = programmes[key]?
                    .filter { seen.insert($0.id).inserted }
                    .sorted { $0.start < $1.start }
            }

            var providerProgrammesByChannelID: [String: [GuideProgramme]] = [:]
            if let providerCache {
                for programme in providerCache.programmes {
                    providerProgrammesByChannelID[programme.channelID.lowercased(), default: []].append(programme)
                }
                for key in Array(providerProgrammesByChannelID.keys) {
                    var seen = Set<String>()
                    providerProgrammesByChannelID[key] = providerProgrammesByChannelID[key]?
                        .filter { seen.insert($0.id).inserted }
                        .sorted { $0.start < $1.start }
                }
            }
            var importedByLowerID: [String: [GuideProgramme]] = [:]
            for (key, value) in programmes where importedByLowerID[key.lowercased()] == nil {
                importedByLowerID[key.lowercased()] = value
            }
            var programmesByStream: [Int: [GuideProgramme]] = [:]
            programmesByStream.reserveCapacity(channels.count)
            for channel in channels {
                let imported: [GuideProgramme]
                if let tvgID = metadata[channel.id]?.tvgID {
                    imported = programmes[tvgID] ?? importedByLowerID[tvgID.lowercased()] ?? []
                } else {
                    imported = []
                }
                let provider: [GuideProgramme]
                if let epgID = channel.epgChannelID?.trimmingCharacters(in: .whitespacesAndNewlines), !epgID.isEmpty {
                    provider = providerProgrammesByChannelID[epgID.lowercased()] ?? []
                } else {
                    provider = []
                }
                let selected = GuideProgrammeSelection.programmes(imported: imported, provider: provider)
                if !selected.isEmpty {
                    programmesByStream[channel.id] = selected
                }
            }

            let now = Date()
            var searchIndex: [Int: String] = [:]
            searchIndex.reserveCapacity(channels.count)
            var providerNamedStreamIDs = Set<Int>()
            for channel in channels {
                let guide = metadata[channel.id]
                let usesProviderName = guide.map {
                    GuideNamePolicy.usesProviderName(tvgID: $0.tvgID, importedName: $0.name)
                } ?? false
                if usesProviderName { providerNamedStreamIDs.insert(channel.id) }
                let schedule = programmesByStream[channel.id] ?? []
                let nearby = schedule.lazy.filter { $0.stop >= now }.prefix(3)
                let importedName = usesProviderName ? "" : (guide?.name ?? "")
                let parts = [channel.name, categoryNames[channel.categoryID ?? ""] ?? "", importedName, guide?.groupTitle ?? ""]
                    + nearby.flatMap { [$0.title, $0.subtitle ?? ""] }
                searchIndex[channel.id] = SportsText.normalize(parts.joined(separator: " "))
            }
            return BuiltGuideIndexes(
                metadataByStreamID: metadata,
                programmesByChannelID: programmes,
                programmesByStreamID: programmesByStream,
                channelSearchIndex: searchIndex,
                providerNamedStreamIDs: providerNamedStreamIDs
            )
        }.value

        guard revision == guideIndexRevision else { return }
        guideMetadataByStreamID = built.metadataByStreamID
        guideProgrammesByChannelID = built.programmesByChannelID
        programmesByStreamID = built.programmesByStreamID
        channelSearchIndex = built.channelSearchIndex
        guideProviderNamedStreamIDs = built.providerNamedStreamIDs
        scheduleFeedMatchesRebuild()
    }
}

private extension String {
    var nonEmpty: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
