import SwiftUI
import UniformTypeIdentifiers

struct MainTabView: View {
    @EnvironmentObject private var model: AppModel
    @State private var tab = 0
    @State private var gamesPath = NavigationPath()

    var body: some View {
        TabView(selection: $tab) {
            findAGame
                .tabItem { Label("Find a Game", systemImage: "sportscourt") }
                .tag(0)
            NavigationStack { CategoriesView() }
                .tabItem { Label("Categories", systemImage: "square.grid.2x2") }
                .tag(1)
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(2)
        }
        .toolbarBackground(GameDayTheme.surface, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
#if DEBUG
        .task {
            // The iPad container opens its own demo game.
            switch DemoScreen.current {
            case "game", "game-bottom", "game-controls": openDemoGame("demo-backups")
            case "game-likely": openDemoGame("demo-likely")
            case "game-nofeed", "game-nofeed-bottom": openDemoGame("demo-nofeed")
            case "search": openDemoGame("demo-backups")
            case "connections", "tvguide": tab = 2
            default: break
            }
        }
#endif
    }

    /// iPad keeps the list beside the video; the iPhone pushes screens.
    @ViewBuilder private var findAGame: some View {
        if DeviceKind.isPad {
            PadGamesView()
        } else {
            NavigationStack(path: $gamesPath) { FindGamesView() }
        }
    }

#if DEBUG
    private func openDemoGame(_ id: String) {
        guard gamesPath.isEmpty, let event = model.events.first(where: { $0.id == id }) else { return }
        gamesPath.append(event)
    }
#endif
}

#if DEBUG
/// `--gameday-screen=<name>` opens one screen directly, for simulator screenshots.
enum DemoScreen {
    static var current: String? {
        let prefix = "--gameday-screen="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
}
#endif

struct FindGamesView: View {
    private enum BrowserMode: String, CaseIterable, Identifiable {
        case games = "Games"
        case channels = "Channels"
        var id: Self { self }
    }

    private struct SectionInputs: Equatable {
        let events: [SportsEvent]
        let favorites: Set<FavoriteTeam>
        let matches: [String: [MatchedFeed]]
        let finishedVisibility: FinishedGameVisibility
        let clock: Date
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set only inside the iPad container, where rows choose instead of push.
    @Environment(PadWatchState.self) private var pad: PadWatchState?
    @State private var search = ""
    @State private var sport: Sport = .all
    @State private var browserMode: BrowserMode = .games
    @State private var displayClock = Date()
    // Sections are rebuilt only when their inputs change, never while drawing:
    // a week holds several hundred events.
    @State private var sections: [GameSection] = []
    @State private var searchKeys: [String: String] = [:]
    @State private var shownSections: [GameSection] = []
    @State private var sports: [Sport] = [.all]
    @State private var showsFinished = false

    private var sectionInputs: SectionInputs {
        SectionInputs(
            events: model.events,
            favorites: model.favorites,
            matches: model.feedMatches,
            finishedVisibility: model.finishedGameVisibility,
            clock: displayClock
        )
    }

    private var filteredChannels: [LiveChannel] {
        let query = SportsText.normalize(search)
        return Array(model.channels.lazy.filter { channel in
            guard model.isChannelEnabled(channel) else { return false }
            return model.channelMatchesSearch(channel, normalizedQuery: query)
        }.prefix(300))
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    Picker("Browse", selection: $browserMode) {
                        ForEach(BrowserMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                    if browserMode == .games && sports.count > 1 { sportChips }
                }
                .listRowBackground(GameDayTheme.background)

                if browserMode == .games {
                    games
                } else {
                    Section("Channels") {
                        if filteredChannels.isEmpty {
                            Text("No enabled channels match these filters.").foregroundStyle(.secondary)
                        } else {
                            ForEach(filteredChannels) { channel in
                                channelRow(channel)
                            }
                            if filteredChannels.count == 300 {
                                Text("Showing the first 300 matches. Search to narrow the catalog.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listRowBackground(GameDayTheme.background)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(GameDayTheme.background)
#if DEBUG
            .task {
                guard DemoScreen.current?.hasPrefix("list-1pm") == true else { return }
                try? await Task.sleep(for: .seconds(1))
                guard let events = shownSections.first(where: { $0.events.count >= 8 })?.events else { return }
                if DemoScreen.current == "list-1pm" {
                    proxy.scrollTo(events[0].id, anchor: UnitPoint(x: 0, y: 0.09))
                } else {
                    proxy.scrollTo(events[events.count - 1].id, anchor: .center)
                }
            }
#endif
        }
        .navigationTitle("Find a Game")
        .modifier(GameListSearch(text: $search))
        .refreshable {
            async let schedules: Void = model.refreshSchedules(force: true)
            async let catalog: Void = model.refreshCatalog(force: true)
            _ = await (schedules, catalog)
            displayClock = Date()
        }
        .navigationDestination(for: SportsEvent.self) { EventWatchView(event: $0) }
        .navigationDestination(for: LiveChannel.self) { WatchView(channel: $0) }
        .task {
            displayClock = Date()
            await model.refreshSchedules()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled else { break }
                await model.refreshLiveStatuses()
                displayClock = Date()
                await model.refreshCatalog()
            }
        }
        .onChange(of: sectionInputs, initial: true) { _, _ in rebuildSections() }
        .onChange(of: search) { _, _ in filterSections() }
        .onChange(of: sport) { _, _ in filterSections() }
        .onChange(of: browserMode) { _, mode in
            if mode == .channels { sport = .all }
        }
    }

    @ViewBuilder private func gameRow(_ event: SportsEvent) -> some View {
        let row = GameRow(event: event, showSport: sport == .all)
        if let pad {
            choiceRow(.game(event), in: pad) { row }
        } else {
            NavigationLink(value: event) { row }
                .listRowBackground(GameDayTheme.background)
        }
    }

    @ViewBuilder private func channelRow(_ channel: LiveChannel) -> some View {
        if let pad {
            choiceRow(.channel(channel), in: pad) { ChannelRow(channel: channel) }
        } else {
            NavigationLink(value: channel) { ChannelRow(channel: channel) }
        }
    }

    /// An iPad row. The open one is raised and edged, and reads as selected.
    private func choiceRow(
        _ choice: WatchSelection, in pad: PadWatchState, @ViewBuilder label: () -> some View
    ) -> some View {
        let isOpen = pad.selection == choice
        return Button {
            // A search keyboard would cover the screen that just opened.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            pad.choose(choice)
        } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // On the content: a game row is one element of its own.
                .accessibilityAddTraits(isOpen ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .listRowBackground(
            (isOpen ? GameDayTheme.surfaceRaised : GameDayTheme.background)
                .overlay(alignment: .leading) {
                    if isOpen { GameDayTheme.purple.frame(width: 4) }
                }
        )
    }

    private var sportChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sports) { item in
                    Button { sport = item } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(sport == item ? .bold : .regular))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(sport == item ? GameDayTheme.purple : GameDayTheme.surfaceRaised, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sport == item ? .isSelected : [])
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 0))
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var games: some View {
        if model.schedulesLoading && model.events.isEmpty {
            HStack { ProgressView(); Text("Updating sports schedules…").foregroundStyle(.secondary) }
        } else if let error = model.scheduleError, model.events.isEmpty {
            ContentUnavailableView {
                Label("Schedules unavailable", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await model.refreshSchedules(force: true) } }
                    .buttonStyle(.borderedProminent).tint(GameDayTheme.purple)
            }
        } else if shownSections.isEmpty {
            ContentUnavailableView("No matching games", systemImage: "sportscourt", description: Text("Try another sport or search, or pull down to refresh."))
        } else {
            ForEach(shownSections) { section in
                let collapsible = GameListFilter.collapsesByDefault(section) && search.isEmpty
                Section {
                    if !collapsible || showsFinished {
                        ForEach(section.events) { event in
                            gameRow(event)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) { FavoriteTeamButtons(event: event) }
                                .contextMenu { FavoriteTeamButtons(event: event) }
                        }
                    }
                } header: {
                    sectionHeader(section, collapsible: collapsible)
                }
            }
        }
    }

    @ViewBuilder private func sectionHeader(_ section: GameSection, collapsible: Bool) -> some View {
        Group {
            if collapsible {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsFinished.toggle() }
                } label: {
                    HStack {
                        Text("\(section.title) · \(section.events.count) games")
                        Spacer()
                        Image(systemName: showsFinished ? "chevron.up" : "chevron.down")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsFinished ? "Expanded" : "Collapsed")
            } else {
                Text(section.title).padding(.vertical, 8)
            }
        }
        .font(.headline)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .foregroundStyle(GameDayTheme.lightPurple)
        .pinnedSectionHeader()
        .accessibilityAddTraits(.isHeader)
    }

    private func rebuildSections() {
        sections = model.gameSections(now: max(displayClock, Date()))
        searchKeys = GameListFilter.searchKeys(sections)
        sports = GameListFilter.sports(in: sections)
        if !sports.contains(sport) { sport = .all }
        filterSections()
    }

    private func filterSections() {
        shownSections = GameListFilter.apply(
            sections, sport: sport, query: SportsText.normalize(search), searchKeys: searchKeys
        )
    }
}

/// The list's search field. The iPhone gets exactly the 0.15 call: naming even
/// the default title mode and placement there hid the field.
private struct GameListSearch: ViewModifier {
    @Binding var text: String

    func body(content: Content) -> some View {
        if DeviceKind.isPad {
            content
                // The iPad's tab bar already takes the top row; a large title under
                // it would push the first game far down the narrow pane.
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Teams, leagues, channels")
                // Rows must not show through the status and search area of the pane.
                .toolbarBackground(GameDayTheme.background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            content.searchable(text: $text, prompt: "Teams, leagues, channels")
        }
    }
}

struct ChannelRow: View {
    @EnvironmentObject private var model: AppModel
    let channel: LiveChannel
    var body: some View {
        HStack(spacing: 12) {
            AsyncImage(url: model.logoURL(for: channel)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFit().padding(4)
                } else {
                    RoundedRectangle(cornerRadius: 10).fill(GameDayTheme.purple.opacity(0.22))
                        .overlay(Image(systemName: "play.fill").foregroundStyle(GameDayTheme.lightPurple))
                }
            }
            .frame(width: 46, height: 46)
            .background(GameDayTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(model.displayName(for: channel)).font(.subheadline.bold()).lineLimit(2)
                if let programme = model.currentProgramme(for: channel) {
                    Text("NOW · \(programme.title)").font(.caption).foregroundStyle(GameDayTheme.lightPurple).lineLimit(1)
                }
                Text(model.displayCategory(for: channel)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.padding(.vertical, 3)
    }
}

struct CategoriesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var search = ""
    @State private var showingSmartDisable = false

    private var filtered: [LiveCategory] {
        search.isEmpty ? model.categories : model.categories.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section {
                Button { showingSmartDisable = true } label: { Label("Smart Disable", systemImage: "wand.and.stars") }
                HStack {
                    Button("Enable all") { model.setAllCategories(enabled: true) }.buttonStyle(.borderless)
                    Spacer()
                    Button("Disable all") { model.setAllCategories(enabled: false) }.buttonStyle(.borderless)
                }
                if model.canUndoSmartSelection { Button("Undo last Smart Disable") { model.undoSmartSelection() } }
                Text("\(model.categories.count - model.disabledCategoryIDs.count) of \(model.categories.count) categories enabled · \(model.enabledChannelCount.formatted()) channels included")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Provider categories") {
                ForEach(filtered) { category in
                    Toggle(isOn: Binding(
                        get: { !model.disabledCategoryIDs.contains(category.id) },
                        set: { model.setCategory(category.id, enabled: $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(category.name).font(.subheadline.bold())
                            Text("\(model.channelCount(in: category.id)) channels").font(.caption).foregroundStyle(.secondary)
                        }
                    }.tint(GameDayTheme.purple)
                }
            }
        }
        .readingWidth()
        .navigationTitle("Categories")
        .searchable(text: $search, prompt: "US, NFL, DAZN…")
        .sheet(isPresented: $showingSmartDisable) { SmartDisableView() }
    }
}

struct SmartDisableView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var config = SmartSelectionConfig.default
    @State private var preview: SmartSelectionResult?
    @State private var isWorking = false
    private let countries = ["US", "UK", "CA", "AU", "IT", "ES", "FR", "DE", "BR", "MX"]

    var body: some View {
        NavigationStack {
            List {
                Section("Countries") {
                    ForEach(countries, id: \.self) { country in Toggle(country, isOn: membershipBinding(country, in: $config.countries)) }
                    Toggle("Keep sports channels without a country label", isOn: $config.keepUnlabeled)
                }
                Section("Sports") {
                    ForEach(Sport.allCases.filter { $0 != .all }) { item in Toggle(item.rawValue, isOn: membershipBinding(item, in: $config.sports)) }
                }
                Section {
                    Button {
                        Task {
                            isWorking = true
                            preview = await model.previewSmartSelection(config)
                            isWorking = false
                        }
                    } label: { if isWorking { ProgressView() } else { Label("Preview selection", systemImage: "eye") } }
                }
                if let preview {
                    Section("Preview") {
                        Text("Keep \(preview.keptCount.formatted()) of \(model.channels.count.formatted()) channels across \(preview.rows.filter { $0.kept > 0 }.count) categories.")
                        ForEach(preview.rows.prefix(100)) { row in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.name).font(.subheadline.bold())
                                Text("\(row.kept) of \(row.total) kept · \(row.reason)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Smart Disable")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { if let preview { model.applySmartSelection(preview); dismiss() } }.disabled(preview == nil)
                }
            }
            .onAppear { config = model.smartConfig }
            .onChange(of: config) { _, _ in preview = nil }
        }
    }

    private func membershipBinding<T: Hashable>(_ value: T, in set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(value) }, set: { enabled in
            if enabled { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) }
        })
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
#if DEBUG
    @State private var showsDemoConnections = false
    @State private var showsDemoGuide = false
#endif

    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
        return "Version \(version) · Build \(build)"
    }

    var body: some View {
        List {
            Section {
                NavigationLink { ConnectionsSettingsView() } label: { SettingsRow(icon: "link", title: "Connections", detail: "Connected · \(model.channels.count.formatted()) channels") }
                NavigationLink { ScoresSettingsView() } label: { SettingsRow(icon: "sportscourt", title: "Scores", detail: model.scoresEnabled ? "On" : "Off") }
                NavigationLink { PlaybackSettingsView() } label: { SettingsRow(icon: "play.rectangle", title: "Playback", detail: model.playbackEngine.title) }
                NavigationLink { TVGuideSettingsView() } label: { SettingsRow(icon: "calendar", title: "TV Guide", detail: model.guideSummary) }
            }
            Section {
                Text("GameDay · Provider credentials are stored only in this \(DeviceKind.name)'s Keychain and are never sent to score sources.")
                Text(versionLabel)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .readingWidth()
        .navigationTitle("Settings")
#if DEBUG
        .navigationDestination(isPresented: $showsDemoConnections) { ConnectionsSettingsView() }
        .navigationDestination(isPresented: $showsDemoGuide) { TVGuideSettingsView() }
        .task {
            showsDemoConnections = DemoScreen.current == "connections"
            showsDemoGuide = DemoScreen.current == "tvguide"
        }
#endif
    }
}

private struct SettingsRow: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        Label { HStack { Text(title); Spacer(); Text(detail).font(.caption).foregroundStyle(.secondary) } }
        icon: { Image(systemName: icon).foregroundStyle(GameDayTheme.lightPurple) }
    }
}

struct ConnectionsSettingsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        List {
            Section("Provider") {
                LabeledContent("Host", value: model.savedHost)
                LabeledContent("Channels", value: model.channels.count.formatted())
                LabeledContent("Categories", value: model.categories.count.formatted())
            }
            Section("Channel list") {
                if let updated = model.catalogFetchedAt {
                    TimelineView(.periodic(from: .now, by: 60)) { _ in
                        Text("Channel list updated \(updated.formatted(.relative(presentation: .named)))")
                    }
                } else {
                    Text("Channel list not updated yet")
                }
                Button { Task { await model.refreshCatalog(force: true) } } label: {
                    if model.catalogRefreshing {
                        HStack(spacing: 8) { ProgressView(); Text("Refreshing channels…") }
                    } else {
                        Label("Refresh channels", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(model.catalogRefreshing)
                if let error = model.catalogRefreshError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            Section { Button("Disconnect Provider", role: .destructive) { model.disconnect() } }
        }
        .readingWidth()
        .navigationTitle("Connections")
    }
}

struct ScoresSettingsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        List {
            Section {
                Toggle("Show live scores", isOn: Binding(get: { model.scoresEnabled }, set: { model.setScoresEnabled($0) }))
                Toggle("Hide scores in game browser", isOn: Binding(get: { model.spoilerFree }, set: { model.setSpoilerFree($0) }))
            }
            Section("Finished games") {
                Picker("Keep after Final", selection: Binding(
                    get: { model.finishedGameVisibility },
                    set: { model.setFinishedGameVisibility($0) }
                )) {
                    ForEach(FinishedGameVisibility.allCases) { value in
                        Text(value.title).tag(value)
                    }
                }
                Text("The timer starts when ESPN changes a game from live to Final. Games that are already Final when first received are hidden immediately instead of estimating when they ended.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section { Text("Scores come from public sports schedule sources. They never receive provider credentials and may be delayed or unavailable.").font(.caption).foregroundStyle(.secondary) }
        }
        .readingWidth()
        .navigationTitle("Scores")
    }
}

struct PlaybackSettingsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        List {
            Section("Engine") {
                Picker("Player", selection: Binding(get: { model.playbackEngine }, set: { model.setPlaybackEngine($0) })) {
                    ForEach(PlaybackEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                Toggle("Fall back to AVKit on failure", isOn: Binding(get: { model.preferBackup }, set: { model.setPreferBackup($0) }))
                    .disabled(model.playbackEngine == .avKit)
            }
            Section("KSPlayer decoding") {
                Toggle("Hardware decoding", isOn: Binding(get: { model.hardwareDecode }, set: { model.setHardwareDecode($0) }))
                Toggle("Asynchronous decompression", isOn: Binding(get: { model.asynchronousDecompression }, set: { model.setAsynchronousDecompression($0) }))
                Toggle("Automatic deinterlacing", isOn: .constant(false))
                    .disabled(true)
                Toggle("Adaptive frame rate", isOn: Binding(get: { model.adaptiveFrameRate }, set: { model.setAdaptiveFrameRate($0) }))
                Toggle("Automatic Picture in Picture", isOn: Binding(get: { model.automaticPiP }, set: { model.setAutomaticPiP($0) }))
            }
            .disabled(model.playbackEngine == .avKit)
            Section {
                Text("Changes apply the next time a feed starts. Automatic deinterlacing is temporarily disabled because it can crash KSPlayer 2.3.4 on some live feeds. Automatic Picture in Picture also depends on the \(DeviceKind.name)'s Start PiP Automatically setting. AVKit remains available as a manual engine and an optional automatic fallback.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .readingWidth()
        .navigationTitle("Playback")
    }
}

struct TVGuideSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingFileImporter = false
    @State private var showingURLImporter = false
    @State private var refreshingProviderGuide = false

    var body: some View {
        List {
            Section {
                Text(model.providerGuideStatus)
                Button {
                    Task {
                        refreshingProviderGuide = true
                        await model.refreshProviderGuide()
                        refreshingProviderGuide = false
                    }
                } label: {
                    if refreshingProviderGuide {
                        HStack(spacing: 8) { ProgressView(); Text("Refreshing provider guide…") }
                    } else {
                        Label("Refresh provider guide", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(refreshingProviderGuide)
            } header: {
                Text("Provider guide")
            } footer: {
                Text("Your provider's guide loads by itself on Wi-Fi. EPGenius or other imports are optional.")
            }
            Section("Sports schedule") {
                LabeledContent("Last refresh", value: model.lastScheduleRefresh?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                Button { Task { await model.refreshSchedules(force: true) } } label: {
                    if model.schedulesLoading { ProgressView() } else { Label("Refresh schedules", systemImage: "arrow.clockwise") }
                }
            }
            Section("Guide sources") {
                Button { showingFileImporter = true } label: { Label("Import M3U from Files", systemImage: "doc.badge.plus") }
                Button { showingURLImporter = true } label: { Label("Add auto-updating M3U URL", systemImage: "link.badge.plus") }
                Button { Task { await model.refreshGuides() } } label: {
                    if model.guideRefreshing { HStack { ProgressView(); Text("Refreshing guides…") } }
                    else { Label("Refresh all guides", systemImage: "arrow.clockwise") }
                }
                .disabled(model.guideRefreshing || model.guideSources.isEmpty)
            }

            if !model.guideSources.isEmpty {
                Section("Assigned to this provider") {
                    ForEach(model.guideSources) { source in
                        GuideSourceRow(source: source)
                    }
                    .onDelete(perform: model.deleteGuideSources)
                    .onMove(perform: model.moveGuideSources)
                }
            }

            if let status = model.guideStatusMessage {
                Section { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            if let error = model.guideErrorMessage {
                Section("Guide warnings") { Text(error).font(.caption).foregroundStyle(.orange) }
            }

            Section("How matching works") {
                Text("GameDay uses exact stream IDs to apply curated channel names, logos, groups, and EPG IDs without saving playlist stream URLs. Exact EPG IDs are used for schedules; higher guide sources take priority when sources overlap.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Local files keep provider credentials entirely on-device. URL sources refresh both channel mappings and XMLTV schedules automatically when the app opens and at least six hours have passed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .readingWidth()
        .navigationTitle("TV Guide")
        .toolbar { EditButton().disabled(model.guideSources.count < 2) }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [UTType(filenameExtension: "m3u") ?? .plainText, .plainText],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await model.importGuideFile(url) }
            } else if case .failure(let error) = result {
                model.guideErrorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showingURLImporter) { GuideURLImportView() }
    }
}

private struct GuideSourceRow: View {
    @EnvironmentObject private var model: AppModel
    let source: GuideSource

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(
                get: { source.enabled },
                set: { enabled in Task { await model.setGuideSource(source, enabled: enabled) } }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.name).font(.subheadline.bold())
                    Text(source.kind.title).font(.caption).foregroundStyle(.secondary)
                }
            }
            .tint(GameDayTheme.purple)

            HStack(spacing: 12) {
                Label("\(source.matchedChannelCount.formatted()) matched", systemImage: "checkmark.circle")
                Label("\(source.programmeCount.formatted()) listings", systemImage: "calendar")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            if let date = source.lastGuideRefresh ?? source.lastPlaylistRefresh {
                Text("Updated \(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let error = source.errorMessage {
                Text(error).font(.caption2).foregroundStyle(.orange)
            }

            Button("Refresh this source") {
                Task { await model.refreshGuide(source) }
            }
            .font(.caption)
            .disabled(model.guideRefreshing)
        }
        .padding(.vertical, 4)
    }
}

private struct GuideURLImportView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Auto-updating playlist") {
                    TextField("Name, such as Dream4K EPGenius", text: $name)
                    TextField("Direct M3U URL", text: $url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                Section {
                    Text("Paste the playlist URL supplied by EPGenius after its Google Drive setup, or another direct M3U URL. GameDay discovers the linked XMLTV guide automatically.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = model.guideErrorMessage {
                    Section { Text(error).font(.caption).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add Guide URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        Task { if await model.addRemoteGuide(url: url, name: name) { dismiss() } }
                    }
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.guideRefreshing)
                }
            }
        }
    }
}
