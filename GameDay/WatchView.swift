import AVKit
@preconcurrency import KSPlayer
import SwiftUI

private enum PlayerSurfaceState: Equatable {
    case loading
    case playing
    case paused
    case failed
}

private struct KSPlayerSurface: UIViewRepresentable {
    let url: URL
    let hardwareDecode: Bool
    let asynchronousDecompression: Bool
    let adaptiveFrameRate: Bool
    let nativeFallback: Bool
    let fillVideo: Bool
    let automaticPiP: Bool
    let pipCommand: Int
    @Binding var state: PlayerSurfaceState
    @Binding var controlsVisible: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(state: $state, controlsVisible: $controlsVisible)
    }

    func makeUIView(context: Context) -> IOSVideoPlayerView {
        let playerView = IOSVideoPlayerView()
        // GameDay owns the centered loading overlay and PiP control.
        playerView.loadingIndector.alpha = 0
        playerView.toolBar.removeArrangedSubview(playerView.toolBar.pipButton)
        playerView.toolBar.pipButton.removeFromSuperview()
        playerView.toolBar.removeArrangedSubview(playerView.landscapeButton)
        playerView.landscapeButton.removeFromSuperview()
        playerView.navigationBar.removeArrangedSubview(playerView.backButton)
        playerView.backButton.removeFromSuperview()
        playerView.delegate = context.coordinator
        context.coordinator.playerView = playerView
        context.coordinator.currentURL = url
        context.coordinator.isFillingVideo = fillVideo
        context.coordinator.lastPiPCommand = pipCommand
        configure(playerView)
        applyContentMode(to: playerView)
        return playerView
    }

    func updateUIView(_ playerView: IOSVideoPlayerView, context: Context) {
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            state = .loading
            playerView.resetPlayer()
            playerView.playerLayer = nil
            configure(playerView)
        }
        if context.coordinator.isFillingVideo != fillVideo {
            context.coordinator.isFillingVideo = fillVideo
            applyContentMode(to: playerView)
        }
        if context.coordinator.lastPiPCommand != pipCommand {
            context.coordinator.lastPiPCommand = pipCommand
            playerView.playerLayer?.isPipActive = true
        }
    }

    private func configure(_ playerView: IOSVideoPlayerView) {
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = nativeFallback ? KSAVPlayer.self : nil
        KSOptions.preferredFrame = adaptiveFrameRate

        let options = KSOptions()
        options.hardwareDecode = hardwareDecode
        options.asynchronousDecompression = asynchronousDecompression
        // KSPlayer 2.3.4 can crash on some live MPEG-TS feeds when this is enabled.
        // Keep it off until the upstream implementation is safe for those streams.
        options.autoDeInterlace = false
        options.isSecondOpen = true
        options.preferredForwardBufferDuration = 2
        options.canStartPictureInPictureAutomaticallyFromInline = automaticPiP

        playerView.set(url: url, options: options)
        playerView.play()
    }

    private func applyContentMode(to playerView: IOSVideoPlayerView) {
        playerView.playerLayer?.player.contentMode = fillVideo ? .scaleAspectFill : .scaleAspectFit
        playerView.clipsToBounds = true
    }

    static func dismantleUIView(_ playerView: IOSVideoPlayerView, coordinator: Coordinator) {
        playerView.pause()
        playerView.delegate = nil
        // Dropping the layer leaves a stream that is still opening connected until
        // the open finishes. The iPad starts the next game soon after, so it shuts
        // the player down now, which aborts the open.
        if DeviceKind.isPad { playerView.playerLayer?.stop() }
        playerView.playerLayer = nil
        coordinator.playerView = nil
        coordinator.currentURL = nil
    }

    final class Coordinator: NSObject, PlayerControllerDelegate {
        weak var playerView: IOSVideoPlayerView?
        var currentURL: URL?
        var isFillingVideo = false
        var lastPiPCommand = 0
        private var state: Binding<PlayerSurfaceState>
        private var controlsVisible: Binding<Bool>

        init(state: Binding<PlayerSurfaceState>, controlsVisible: Binding<Bool>) {
            self.state = state
            self.controlsVisible = controlsVisible
        }

        func playerController(state playerState: KSPlayerState) {
            playerView?.playerLayer?.player.contentMode = isFillingVideo ? .scaleAspectFill : .scaleAspectFit
            switch playerState {
            case .bufferFinished: state.wrappedValue = .playing
            case .paused: state.wrappedValue = .paused
            case .error: state.wrappedValue = .failed
            default: state.wrappedValue = .loading
            }
        }

        func playerController(currentTime: TimeInterval, totalTime: TimeInterval) {}
        func playerController(finish error: Error?) {
            if error != nil { state.wrappedValue = .failed }
        }
        func playerController(maskShow: Bool) {
            DispatchQueue.main.async { [controlsVisible] in
                controlsVisible.wrappedValue = maskShow
            }
        }
        func playerController(action: PlayerButtonType) {}
        func playerController(bufferedCount: Int, consumeTime: TimeInterval) {}
        func playerController(seek: TimeInterval) {}
    }
}

/// Puts SwiftUI buttons in a UIKit layer of their own above the player. Drawn
/// straight over it on iPad, their touches go to KSPlayer's tap recognizer and
/// only hide the controls.
private struct OwnTouchLayer<Content: View>: UIViewControllerRepresentable {
    let isEnabled: Bool
    let content: Content

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let controller = UIHostingController(rootView: content)
        controller.safeAreaRegions = []
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
        controller.rootView = content
        controller.view.isUserInteractionEnabled = isEnabled
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiViewController: UIHostingController<Content>, context: Context
    ) -> CGSize? {
        uiViewController.sizeThatFits(in: UIView.layoutFittingExpandedSize)
    }
}

private struct GameDayPlayerSurface: View {
    @EnvironmentObject private var model: AppModel
    let url: URL
    let engine: PlaybackEngine
    let isFullscreen: Bool
    let toggleFullscreen: () -> Void
    @State private var nativePlayer: AVPlayer?
    @State private var state = PlayerSurfaceState.loading
    @State private var pipCommand = 0
    @State private var controlsVisible = true
    @State private var fillVideo = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            if engine == .ksPlayer {
                KSPlayerSurface(
                    url: url,
                    hardwareDecode: model.hardwareDecode,
                    asynchronousDecompression: model.asynchronousDecompression,
                    adaptiveFrameRate: model.adaptiveFrameRate,
                    nativeFallback: model.preferBackup,
                    fillVideo: fillVideo,
                    automaticPiP: model.automaticPiP,
                    pipCommand: pipCommand,
                    state: $state,
                    controlsVisible: $controlsVisible
                )
            } else if let nativePlayer {
                VideoPlayer(player: nativePlayer)
            }

            if state == .loading {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(engine == .ksPlayer ? "Opening with KSPlayer…" : "Opening with AVKit…")
                        .font(.caption).foregroundStyle(.white.opacity(0.8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .allowsHitTesting(false)
            } else if state == .failed {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2).foregroundStyle(GameDayTheme.lightPurple)
                    Text("This feed could not be played")
                        .font(.subheadline.bold()).foregroundStyle(.white)
                    Text(engine == .ksPlayer && !model.preferBackup ? "Try enabling AVKit fallback in Playback settings." : "Try another provider feed.")
                        .font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }

            controlLayer
                .padding(12)
                .zIndex(10)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
                .animation(.easeInOut(duration: 0.25), value: controlsVisible)
        }
        .onAppear {
            guard engine == .avKit else { return }
            let player = AVPlayer(url: url)
            nativePlayer = player
            player.play()
            state = .playing
        }
        .onDisappear {
            nativePlayer?.pause()
            nativePlayer?.replaceCurrentItem(with: nil)
            nativePlayer = nil
        }
    }

    @ViewBuilder private var controlLayer: some View {
        if DeviceKind.isPad {
            OwnTouchLayer(isEnabled: controlsVisible, content: controlRow)
        } else {
            controlRow
        }
    }

    private var controlRow: some View {
        HStack(spacing: 10) {
            if engine == .ksPlayer, isFullscreen {
                Button { fillVideo.toggle() } label: {
                    Image(systemName: fillVideo ? "rectangle.inset.filled" : "rectangle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.62), in: Circle())
                }
                .accessibilityLabel(fillVideo ? "Fit video to screen" : "Fill screen with video")
            }
            if engine == .ksPlayer {
                Button { pipCommand += 1 } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.62), in: Circle())
                }
                .accessibilityLabel("Start Picture in Picture")
            }
            Button(action: toggleFullscreen) {
                Image(systemName: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.62), in: Circle())
            }
            .accessibilityLabel(isFullscreen ? "Exit full screen" : "Enter full screen")
        }
        .buttonStyle(.plain)
    }
}

struct WatchView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(PadWatchState.self) private var pad: PadWatchState?
    @Environment(\.paneHidesBar) private var paneHidesBar
    let channel: LiveChannel
    @State private var activeURL: URL?
    @State private var activeEngine: PlaybackEngine?
    @State private var status = "Ready to play"

    /// The iPad asks for full screen; the iPhone gets it by turning sideways.
    private var fullscreen: Bool { activeURL != nil && (pad?.isFullscreen ?? (verticalSizeClass == .compact)) }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let activeURL, let activeEngine {
                        GameDayPlayerSurface(
                            url: activeURL,
                            engine: activeEngine,
                            isFullscreen: fullscreen,
                            toggleFullscreen: toggleFullscreen
                        )
                        .id("\(activeEngine.rawValue)-\(activeURL.absoluteString)")
                    } else {
                        VStack(spacing: 9) {
                            Image(systemName: "play.rectangle.fill").font(.system(size: 38)).foregroundStyle(GameDayTheme.lightPurple)
                            Text(status).font(.subheadline.bold())
                            Text("Tap Play to open this provider feed").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: geometry.size.width, height: VideoSizing.height(in: geometry.size, isFullscreen: fullscreen, isPad: DeviceKind.isPad))

                if !fullscreen {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(model.displayName(for: channel)).font(.title3.bold())
                        if let programme = model.currentProgramme(for: channel) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("NOW · \(programme.title)").font(.subheadline.bold()).foregroundStyle(GameDayTheme.lightPurple)
                                if let description = programme.description {
                                    Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                }
                            }
                        }
                        if let next = model.nextProgramme(for: channel) {
                            Text("NEXT · \(next.start.formatted(date: .omitted, time: .shortened)) · \(next.title)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        HStack {
                            VStack(alignment: .leading) {
                                Text("PROVIDER FEED").font(.caption2.bold()).tracking(1.4).foregroundStyle(GameDayTheme.lightPurple)
                                Text(channel.containerExtension?.uppercased() ?? "LIVE").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(activeURL == nil ? "Play" : "Stop") { activeURL == nil ? startPlayback() : stopPlayback() }
                                .buttonStyle(.borderedProminent).tint(GameDayTheme.purple)
                        }
                        Text(activeEngine?.title ?? "Default player: \(model.playbackEngine.title)")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(18)
                }
            }
        }
        .toolbar(fullscreen || paneHidesBar ? .hidden : .visible, for: .navigationBar)
        .toolbar(fullscreen ? .hidden : .visible, for: .tabBar)
        .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
        .background(GameDayTheme.background)
        .navigationTitle("Watch")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: activeURL) { _, value in
            AppOrientation.setPlayerActive(value != nil)
            if value == nil { pad?.isFullscreen = false }
        }
        .onDisappear {
            AppOrientation.setPlayerActive(false)
            pad?.isFullscreen = false
            stopPlayback()
        }
    }

    private func toggleFullscreen() {
        if let pad {
            pad.isFullscreen.toggle()
        } else {
            AppOrientation.toggleFullscreen(isCurrentlyLandscape: fullscreen)
        }
    }

    private func startPlayback() {
        guard let url = model.streamURL(for: channel) else { status = "This feed URL is unavailable"; return }
        activeEngine = model.playbackEngine
        activeURL = url
    }

    private func stopPlayback() {
        AppOrientation.setPlayerActive(false)
        activeURL = nil
        activeEngine = nil
    }
}

struct EventWatchView: View {
    private struct FeedInputs: Equatable {
        let eventID: String
        let matches: [MatchedFeed]?
        let catalogFetchedAt: Date?
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(PadWatchState.self) private var pad: PadWatchState?
    @Environment(\.paneHidesBar) private var paneHidesBar
    /// On iPad this one screen serves every game the owner picks.
    let event: SportsEvent
    @State private var selection = FeedSelection()
    @State private var activeURL: URL?
    @State private var activeEngine: PlaybackEngine?
    @State private var loadingFeeds = true
    @State private var showsPossible = false
    @State private var handoff = GameHandoff()
    @State private var shownEventID: String?
    /// Part of the player's identity, so a new game never inherits a player.
    @State private var gameCount = 0
#if DEBUG
    @State private var showsDemoSearch = false
#endif

    private var fullscreen: Bool { activeURL != nil && (pad?.isFullscreen ?? (verticalSizeClass == .compact)) }
    /// Scores and the game clock keep moving after the screen opens.
    private var current: SportsEvent { model.events.first { $0.id == event.id } ?? event }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    if let activeURL, let activeEngine {
                        GameDayPlayerSurface(
                            url: activeURL,
                            engine: activeEngine,
                            isFullscreen: fullscreen,
                            toggleFullscreen: toggleFullscreen
                        )
                        .id("\(gameCount)-\(activeEngine.rawValue)-\(activeURL.absoluteString)")
                    } else {
                        poster
                    }
                }
                .frame(width: geometry.size.width, height: VideoSizing.height(in: geometry.size, isFullscreen: fullscreen, isPad: DeviceKind.isPad))

                if !fullscreen {
                    if pad != nil, hasFeedControls {
                        feedControls
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                    }
                    ScrollViewReader { proxy in
                        List {
                            Group {
                                matchup
                                feedSections
                            }
                            .listRowBackground(GameDayTheme.background)
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .listSectionSpacing(.compact)
#if DEBUG
                        .task {
                            if DemoScreen.current == "game-nofeed-bottom" {
                                try? await Task.sleep(for: .seconds(2))
                                proxy.scrollTo("no-feed", anchor: .bottom)
                            }
                            if DemoScreen.current == "game-controls" {
                                try? await Task.sleep(for: .seconds(2))
                                proxy.scrollTo("feed-controls", anchor: .bottom)
                            }
                            guard DemoScreen.current == "game-bottom" else { return }
                            try? await Task.sleep(for: .seconds(1))
                            showsPossible = true
                            try? await Task.sleep(for: .seconds(1))
                            if let last = selection.possible.last { proxy.scrollTo(last.id, anchor: .center) }
                        }
#endif
                    }
                    // Another game starts at the top of its own feed list.
                    .id(event.id)
                }
            }
        }
        .toolbar(fullscreen || paneHidesBar ? .hidden : .visible, for: .navigationBar)
        .toolbar(fullscreen ? .hidden : .visible, for: .tabBar)
        .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
        .background(GameDayTheme.background)
        .navigationTitle(event.league)
        .navigationBarTitleDisplayMode(.inline)
#if DEBUG
        .navigationDestination(isPresented: $showsDemoSearch) { ChannelSearchView(query: searchQuery) }
        .task { showsDemoSearch = DemoScreen.current == "search" }
#endif
        .onChange(of: event.id, initial: true) { _, _ in showCurrentGame() }
        .task(id: FeedInputs(eventID: event.id, matches: model.feedMatches[event.id], catalogFetchedAt: model.catalogFetchedAt)) {
            showCurrentGame()
            let eventID = event.id
            let feeds = await model.matchedFeeds(for: current)
            // A result for a game that is no longer chosen changes nothing.
            guard !Task.isCancelled, pad?.isChosen(eventID: eventID) ?? true else { return }
            selection.update(feeds)
            loadingFeeds = false
            var feed = handoff.feedToStart(eventID: eventID, selected: selection.selected)
            if feed == nil, let start = handoff.startTime(eventID: eventID) {
                // The Play button shows meanwhile; pressing it starts at once.
                try? await Task.sleep(until: start, clock: .continuous)
                guard !Task.isCancelled, pad?.isChosen(eventID: eventID) ?? true else { return }
                feed = handoff.feedToStart(eventID: eventID, selected: selection.selected)
            }
            if let feed { play(feed) }
        }
        .onChange(of: activeURL) { _, value in
            AppOrientation.setPlayerActive(value != nil)
            if value == nil { pad?.isFullscreen = false }
        }
        .onDisappear {
            AppOrientation.setPlayerActive(false)
            pad?.isFullscreen = false
            handoff.cancel()
            stop()
        }
    }

    /// Resets the screen when the iPad list hands it another game.
    private func showCurrentGame() {
        guard shownEventID != event.id else { return }
        if shownEventID != nil {
            handoff.switched(to: event.id, wasPlaying: activeURL != nil)
            stop()
            gameCount += 1
            selection = FeedSelection()
            loadingFeeds = true
            showsPossible = false
        }
        shownEventID = event.id
    }

    private func toggleFullscreen() {
        if let pad {
            pad.isFullscreen.toggle()
        } else {
            AppOrientation.toggleFullscreen(isCurrentlyLandscape: fullscreen)
        }
    }

    /// The video area before playback: the one Play button on the screen.
    @ViewBuilder private var poster: some View {
        if let feed = selection.selected {
            Button { play(feed) } label: {
                Label("Play", systemImage: "play.fill")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 36)
                    .frame(minHeight: 60)
                    .background(GameDayTheme.purple, in: Capsule())
            }
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityLabel("Play \(model.displayName(for: feed.channel))")
        } else {
            VStack(spacing: 8) {
                if loadingFeeds {
                    ProgressView()
                    Text("Checking feeds…")
                } else {
                    Image(systemName: "tv.slash").font(.largeTitle).foregroundStyle(GameDayTheme.muted)
                    Text("Nothing to play yet")
                }
            }
            .font(.subheadline.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    private var matchup: some View {
        let game = current
        let teams = GamePresentation.matchup(game)
        return VStack(alignment: .leading, spacing: 2) {
            GameTimeLabel(event: game)
            if teams.count == 2 {
                ForEach(teams, id: \.name) { team in
                    teamLine(team, in: game)
                }
            } else {
                Text(game.title)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !game.broadcasts.isEmpty {
                Text("On \(game.broadcasts.joined(separator: ", "))")
                    .font(.footnote)
                    .foregroundStyle(GameDayTheme.muted)
            }
        }
        .listRowSeparator(.hidden)
    }

    private func teamLine(_ team: SportsTeam, in game: SportsEvent) -> some View {
        let favorite = FavoriteTeam(sport: game.sport, name: team.name)
        let isFavorite = model.favorites.contains(favorite)
        // At the largest sizes the star moves under the name, which then has the full width.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(team.name)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
            if model.scoresEnabled, let score = game.score,
               let points = GamePresentation.teamScore(for: team, in: score) {
                Text(points).font(.title2.weight(.bold).monospacedDigit())
            }
            Button { model.toggleFavorite(favorite) } label: {
                HStack(spacing: 8) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                    // On its own line a bare star is unclear, so say which team.
                    if typeSize.isAccessibilitySize {
                        Text("\(isFavorite ? "Unfavorite" : "Favorite") \(GamePresentation.shortName(team))")
                            .font(.subheadline)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(isFavorite ? GameDayTheme.lightPurple : GameDayTheme.muted)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(isFavorite ? "Unfavorite" : "Favorite") \(GamePresentation.shortName(team))")
        }
    }

    private var hasFeedControls: Bool {
        selection.selected != nil && (activeURL != nil || selection.next() != nil)
    }

    /// Stop and Next: a row of the list on iPhone, fixed under the video on iPad
    /// so they never fall below the fold.
    @ViewBuilder private var feedControls: some View {
        let controls = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        controls {
            if activeURL != nil {
                Button {
                    handoff.cancel()
                    stop()
                } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity, minHeight: 32)
                }
            }
            if let next = selection.next() {
                Button { select(next) } label: {
                    Label("Next", systemImage: "forward.fill").frame(maxWidth: .infinity, minHeight: 32)
                }
                .accessibilityHint("Plays the next feed")
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .tint(GameDayTheme.lightPurple)
    }

    @ViewBuilder private var feedSections: some View {
        if let selected = selection.selected {
            Section {
                FeedSummary(feed: selected)
                    .listRowSeparator(.hidden)
                if pad == nil, hasFeedControls {
                    feedControls
                        .id("feed-controls")
                        .listRowSeparator(.hidden)
                }
            } header: {
                sectionTitle(activeURL == nil ? "Selected feed" : "Playing")
            }
        }

        if loadingFeeds {
            HStack(spacing: 8) { ProgressView(); Text("Matching provider feeds…").foregroundStyle(.secondary) }
        } else if !selection.feeds.contains(where: { $0.tier != .possible }) {
            noFeed.id("no-feed")
        }

        feedSection("Backups", selection.backups)
        feedSection("Likely", selection.likely)

        if !selection.possible.isEmpty {
            Section {
                if showsPossible {
                    ForEach(selection.possible) { feedButton($0) }
                }
            } header: {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showsPossible.toggle() }
                } label: {
                    HStack {
                        header("Other Possibilities (\(selection.possible.count))")
                        Spacer()
                        Image(systemName: showsPossible ? "chevron.up" : "chevron.down")
                            .foregroundStyle(GameDayTheme.lightPurple)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pinnedSectionHeader()
                .accessibilityValue(showsPossible ? "Expanded" : "Collapsed")
            }
        }
    }

    private var searchQuery: String {
        GamePresentation.matchup(current).first.map(GamePresentation.shortName) ?? ""
    }

    private var noFeed: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No feed for this game yet").font(.headline)
            Text(selection.possible.isEmpty
                 ? "Providers often name game channels close to kickoff. Refresh the channel list, or search it yourself."
                 : "Refresh the channel list, search it, or try one of the Other Possibilities below.")
                .font(.subheadline)
                .foregroundStyle(GameDayTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button { Task { await model.refreshCatalog(force: true) } } label: {
                Group {
                    if model.catalogRefreshing {
                        HStack(spacing: 8) { ProgressView(); Text("Refreshing channels…") }
                    } else if typeSize.isAccessibilitySize {
                        Text("Refresh channels")
                    } else {
                        Label("Refresh channels", systemImage: "arrow.clockwise")
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: 14))
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .tint(GameDayTheme.purple)
            .disabled(model.catalogRefreshing)
            searchChannelsLink
            if let error = model.catalogRefreshError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 6)
    }

    /// On iPad the push goes through the pane's path, so choosing another game
    /// can clear it.
    @ViewBuilder private var searchChannelsLink: some View {
        let label = Label("Search channels", systemImage: "magnifyingglass").frame(minHeight: 44)
        if pad != nil {
            NavigationLink(value: ChannelSearchRoute(query: searchQuery)) { label }
        } else {
            NavigationLink { ChannelSearchView(query: searchQuery) } label: { label }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(GameDayTheme.lightPurple)
            .textCase(nil)
    }

    private func sectionTitle(_ title: String) -> some View {
        header(title).padding(.vertical, 6).pinnedSectionHeader()
    }

    @ViewBuilder private func feedSection(_ title: String, _ feeds: [MatchedFeed]) -> some View {
        if !feeds.isEmpty {
            Section {
                ForEach(feeds) { feedButton($0) }
            } header: {
                sectionTitle(title)
            }
        }
    }

    private func feedButton(_ feed: MatchedFeed) -> some View {
        Button { select(feed) } label: {
            HStack(spacing: 12) {
                FeedSummary(feed: feed)
                Image(systemName: "play.circle")
                    .font(.title2)
                    .foregroundStyle(GameDayTheme.lightPurple)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Plays this feed")
    }

    private func select(_ feed: MatchedFeed) {
        selection.pick(feed)
        play(feed)
    }

    private func play(_ feed: MatchedFeed) {
        // Play, a picked feed and Next all settle what should be on.
        handoff.cancel()
        stop()
        selection.commit()
        guard let url = model.streamURL(for: feed.channel) else { return }
        activeEngine = model.playbackEngine
        activeURL = url
    }

    private func stop() {
        AppOrientation.setPlayerActive(false)
        activeURL = nil
        activeEngine = nil
    }
}
