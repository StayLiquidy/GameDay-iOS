import CoreGraphics
import UIKit

@MainActor
enum DeviceKind {
    static let isPad: Bool = UIDevice.current.userInterfaceIdiom == .pad
    static let name: String = isPad ? "iPad" : "iPhone"
}

enum WatchSelection: Hashable {
    case game(SportsEvent)
    case channel(LiveChannel)

    var id: String {
        switch self {
        case .game(let event): "game-\(event.id)"
        case .channel(let channel): "channel-\(channel.streamID)"
        }
    }

    static func == (lhs: WatchSelection, rhs: WatchSelection) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct PaneLayout: Equatable {
    let listWidth: CGFloat
    let watchWidth: CGFloat
    let isSideBySide: Bool

    /// Beside the list the watch pane needs no bar until it has somewhere to go
    /// back from, which leaves that height to the video and its controls.
    func hidesWatchBar(hasPushedScreen: Bool) -> Bool {
        isSideBySide && !hasPushedScreen
    }

    static func make(size: CGSize, hasSelection: Bool, isFullscreen: Bool) -> PaneLayout {
        let width = max(0, size.width)
        let height = max(0, size.height)
        if isFullscreen && hasSelection {
            return PaneLayout(listWidth: 0, watchWidth: width, isSideBySide: false)
        }
        if width >= 960 && width > height {
            let listWidth = min(max(width * 0.34, 320), 400)
            return PaneLayout(listWidth: listWidth, watchWidth: width - listWidth, isSideBySide: true)
        }
        if hasSelection {
            return PaneLayout(listWidth: 0, watchWidth: width, isSideBySide: false)
        }
        return PaneLayout(listWidth: width, watchWidth: 0, isSideBySide: false)
    }
}

enum VideoSizing {
    static func height(in size: CGSize, isFullscreen: Bool, isPad: Bool) -> CGFloat {
        let width = max(0, size.width)
        let height = max(0, size.height)
        if isFullscreen { return height }
        let widescreenHeight = width * 9 / 16
        return isPad ? min(widescreenHeight, height * 0.6) : widescreenHeight
    }
}

struct GameHandoff {
    /// The old stream's connection has to close before the next one opens, and a
    /// game tapped past on the way to another should not open at all.
    static let settle: Duration = .milliseconds(600)

    private var waiting: (eventID: String, start: ContinuousClock.Instant)?

    /// A handoff that is still waiting counts as playing: the first tap already
    /// stopped the stream, and the owner has not asked to stop watching.
    mutating func switched(to eventID: String, wasPlaying: Bool, at now: ContinuousClock.Instant = .now) {
        waiting = wasPlaying || waiting != nil ? (eventID, now + Self.settle) : nil
    }

    /// When a confirmed feed that is being held may start.
    func startTime(eventID: String) -> ContinuousClock.Instant? {
        waiting?.eventID == eventID ? waiting?.start : nil
    }

    mutating func feedToStart(
        eventID: String, selected: MatchedFeed?, at now: ContinuousClock.Instant = .now
    ) -> MatchedFeed? {
        guard let waiting, waiting.eventID == eventID else { return nil }
        // The new game's first result without a confirmed feed ends the handoff,
        // so a feed that turns up minutes later never starts by itself.
        guard let selected, selected.tier == .confirmed else {
            self.waiting = nil
            return nil
        }
        guard now >= waiting.start else { return nil }
        self.waiting = nil
        return selected
    }

    mutating func cancel() {
        waiting = nil
    }
}
