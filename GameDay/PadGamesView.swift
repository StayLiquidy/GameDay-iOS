import SwiftUI

/// What the iPad's two panes share: what is being watched, and how.
@MainActor
@Observable
final class PadWatchState {
    private(set) var selection: WatchSelection?
    var isFullscreen = false
    /// Screens pushed inside the watch pane, such as "Search channels".
    var path = NavigationPath()
    /// The pane stack's identity. SwiftUI can leave the top screen showing when
    /// two are popped at once, so pushed screens are cleared with a new stack.
    /// The game screen under them has already stopped its stream.
    private(set) var stackID = 0

    func choose(_ new: WatchSelection) {
        guard new != selection else {
            // Tapping the open row again goes back to its own screen. One pushed
            // screen pops, which leaves that screen as it was.
            if path.count == 1 { path.removeLast() } else { clearPushedScreens() }
            return
        }
        clearPushedScreens()
        selection = new
    }

    private func clearPushedScreens() {
        guard !path.isEmpty else { return }
        path = NavigationPath()
        stackID += 1
    }

    func close() {
        isFullscreen = false
        path = NavigationPath()
        selection = nil
    }

    /// Read by async work, which must not act for a game the owner has left.
    func isChosen(eventID: String) -> Bool {
        if case .game(let event) = selection { return event.id == eventID }
        return false
    }
}

struct ChannelSearchRoute: Hashable {
    let query: String
}

/// The iPad's first tab: the list beside the video when there is room. Both
/// panes are always in the tree and only their size and visibility change, so
/// rotating, resizing or full screen never rebuilds the player.
struct PadGamesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pad = PadWatchState()

    var body: some View {
        GeometryReader { geometry in
            let layout = PaneLayout.make(
                size: geometry.size, hasSelection: pad.selection != nil, isFullscreen: pad.isFullscreen
            )
            let showsList = layout.listWidth > 0
            let showsWatch = layout.watchWidth > 0

            ZStack(alignment: .topLeading) {
                NavigationStack { FindGamesView() }
                    .frame(width: showsList ? layout.listWidth : geometry.size.width, height: geometry.size.height)
                    .padPane(isVisible: showsList)

                NavigationStack(path: $pad.path) {
                    watchRoot(showsBack: !layout.isSideBySide)
                        .navigationDestination(for: ChannelSearchRoute.self) { ChannelSearchView(query: $0.query) }
                        .navigationDestination(for: LiveChannel.self) { WatchView(channel: $0).ignoresSafeArea(.keyboard) }
                }
                .environment(\.paneHidesBar, layout.hidesWatchBar(hasPushedScreen: !pad.path.isEmpty))
                .id(pad.stackID)
                .frame(width: showsWatch ? layout.watchWidth : geometry.size.width, height: geometry.size.height)
                .padPane(isVisible: showsWatch)
                .offset(x: layout.listWidth)

                if layout.isSideBySide {
                    Rectangle()
                        .fill(GameDayTheme.surfaceRaised)
                        .frame(width: 1, height: geometry.size.height)
                        .offset(x: layout.listWidth)
                        .ignoresSafeArea(.container, edges: .vertical)
                        .accessibilityHidden(true)
                }
            }
        }
        // The keyboard covers the panes instead of shrinking them: the video keeps
        // its size, and the layout keeps its orientation, while the owner types.
        .ignoresSafeArea(.keyboard)
        .ignoresSafeArea(.container, edges: pad.isFullscreen ? .all : [])
        .background(GameDayTheme.background.ignoresSafeArea())
        .toolbar(pad.isFullscreen ? .hidden : .visible, for: .tabBar)
        .statusBarHidden(pad.isFullscreen)
        .persistentSystemOverlays(pad.isFullscreen ? .hidden : .automatic)
        .environment(pad)
#if DEBUG
        .task { openDemoScreen() }
#endif
    }

    @ViewBuilder private func watchRoot(showsBack: Bool) -> some View {
        Group {
            switch pad.selection {
            case .game(let event):
                // One view for every game, so switching keeps the handoff.
                EventWatchView(event: event)
            case .channel(let channel):
                WatchView(channel: channel).id(channel.streamID)
            case nil:
                PadIdleView()
            }
        }
        // The stack avoids the keyboard again for its own screens, so the video
        // has to opt out here too. "Search channels" still moves clear of it.
        .ignoresSafeArea(.keyboard)
        .toolbar {
            if showsBack {
                ToolbarItem(placement: .topBarLeading) {
                    Button { pad.close() } label: {
                        Label("Back to games", systemImage: "chevron.left")
                    }
                }
            }
        }
    }

#if DEBUG
    private func openDemoScreen() {
        let id: String
        switch DemoScreen.current {
        case "game", "game-bottom", "game-controls", "search": id = "demo-backups"
        case "game-likely": id = "demo-likely"
        case "game-nofeed", "game-nofeed-bottom": id = "demo-nofeed"
        default: return
        }
        guard pad.selection == nil, let event = model.events.first(where: { $0.id == id }) else { return }
        pad.choose(.game(event))
    }
#endif
}

extension EnvironmentValues {
    /// True while the iPad watch pane's own screen needs no navigation bar.
    @Entry var paneHidesBar = false
}

/// Nothing chosen yet: a dark screen where the video will play.
private struct PadIdleView: View {
    @Environment(\.paneHidesBar) private var paneHidesBar

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    Image(systemName: "play.tv")
                        .font(.largeTitle)
                        .foregroundStyle(GameDayTheme.muted)
                        .accessibilityHidden(true)
                    Text("Pick a game")
                        .font(.title3.weight(.semibold))
                    Text("It plays here, and the list stays put.")
                        .font(.subheadline)
                        .foregroundStyle(GameDayTheme.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .frame(
                    width: geometry.size.width,
                    height: VideoSizing.height(in: geometry.size, isFullscreen: false, isPad: true)
                )
                // Only the screen itself is black, not the space above it.
                .background(Color.black, ignoresSafeAreaEdges: [])
                Spacer(minLength: 0)
            }
        }
        .background(GameDayTheme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(paneHidesBar ? .hidden : .visible, for: .navigationBar)
    }
}

private extension View {
    /// A pane that is off screen stays alive but takes no touches or focus and
    /// is not read by VoiceOver.
    func padPane(isVisible: Bool) -> some View {
        opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .disabled(!isVisible)
            // A container element, so hiding also reaches the list's cells.
            .accessibilityElement(children: .contain)
            .accessibilityHidden(!isVisible)
            .zIndex(isVisible ? 1 : 0)
    }
}
