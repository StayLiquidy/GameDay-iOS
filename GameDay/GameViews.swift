import SwiftUI

/// One game in the list: the matchup is the largest thing in it.
struct GameRow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    let event: SportsEvent
    let showSport: Bool

    private var showScore: Bool { model.scoresEnabled && !model.spoilerFree }
    private var status: FeedStatus? { FeedStatus(feeds: model.feedMatches[event.id]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            matchup
            if let status { FeedStatusLabel(status: status) }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(GamePresentation.accessibilityLabel(
            event, status: status, showScore: showScore, favorites: model.favorites, now: Date()
        ))
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            GameTimeLabel(event: event)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            let context = ([showSport ? event.sport.rawValue : nil] + [event.broadcasts.joined(separator: ", ")])
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: "  ")
            if !context.isEmpty {
                Text(context)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(GameDayTheme.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
        }
    }

    @ViewBuilder private var matchup: some View {
        let teams = GamePresentation.matchup(event)
        if teams.count == 2 {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(teams, id: \.name) { team in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(team.name)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        if model.favorites.contains(FavoriteTeam(sport: event.sport, name: team.name)) {
                            Image(systemName: "star.fill")
                                .font(.footnote)
                                .foregroundStyle(GameDayTheme.lightPurple)
                        }
                        Spacer(minLength: 4)
                        if showScore, let score = event.score,
                           let points = GamePresentation.teamScore(for: team, in: score) {
                            Text(points).font(.title3.weight(.bold).monospacedDigit())
                        }
                    }
                }
            }
        } else {
            Text(event.title)
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Kickoff time, or an unmistakable LIVE marker with the game clock.
struct GameTimeLabel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let event: SportsEvent

    var body: some View {
        if event.isLive {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                Text("LIVE")
                    .font(.footnote.weight(.heavy))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(GameDayTheme.live, in: RoundedRectangle(cornerRadius: 4))
                Text(event.status)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(GameDayTheme.live)
            }
        } else {
            Text(GamePresentation.timeText(event, now: Date()))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
        }
    }
}

struct FeedStatusLabel: View {
    let status: FeedStatus

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: status.symbol)
            Text(status.label)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(color)
    }

    private var color: Color {
        switch status {
        case .ready: GameDayTheme.lightPurple
        case .likely: .primary
        case .noFeed: GameDayTheme.muted
        }
    }
}

/// "Favorite Lions" / "Unfavorite Lions", used by the row's swipe and context menus.
struct FavoriteTeamButtons: View {
    @EnvironmentObject private var model: AppModel
    let event: SportsEvent

    var body: some View {
        ForEach(GamePresentation.matchup(event), id: \.name) { team in
            let favorite = FavoriteTeam(sport: event.sport, name: team.name)
            let isFavorite = model.favorites.contains(favorite)
            Button {
                model.toggleFavorite(favorite)
            } label: {
                Label(
                    "\(isFavorite ? "Unfavorite" : "Favorite") \(GamePresentation.shortName(team))",
                    systemImage: isFavorite ? "star.slash" : "star"
                )
            }
            .tint(GameDayTheme.purple)
        }
    }
}

/// One provider feed on the game screen.
struct FeedSummary: View {
    @EnvironmentObject private var model: AppModel
    let feed: MatchedFeed

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.displayName(for: feed.channel))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(GameDayTheme.muted)
            if let programme = model.currentProgramme(for: feed.channel) {
                Text("On now: \(programme.title)")
                    .font(.footnote)
                    .foregroundStyle(GameDayTheme.lightPurple)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var detail: String {
        feed.advertisedQuality == "LIVE" ? feed.reason : "\(feed.advertisedQuality). \(feed.reason)"
    }
}

/// Channel search opened from a game that has no feed.
struct ChannelSearchView: View {
    @EnvironmentObject private var model: AppModel
    @State private var search: String
    @State private var results: [LiveChannel] = []

    init(query: String) {
        _search = State(initialValue: query)
    }

    var body: some View {
        List {
            if results.isEmpty {
                Text("No enabled channels match. Try another team name or network.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(results) { channel in
                    NavigationLink(value: channel) { ChannelRow(channel: channel) }
                }
                if results.count == 300 {
                    Text("Showing the first 300 matches. Search to narrow the list.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Channels")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Teams or networks")
        .onChange(of: search, initial: true) { _, _ in update() }
        .onChange(of: model.catalogFetchedAt) { _, _ in update() }
    }

    private func update() {
        let query = SportsText.normalize(search)
        results = Array(model.channels.lazy.filter { channel in
            model.isChannelEnabled(channel) && model.channelMatchesSearch(channel, normalizedQuery: query)
        }.prefix(300))
    }
}
