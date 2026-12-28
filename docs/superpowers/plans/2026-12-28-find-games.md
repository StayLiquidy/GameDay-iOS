# Find Games Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans for the tasks assigned to you. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Tapping any game opens the right live channel, including when many NFL games start at once.

**Architecture:** A silent catalog refresh keeps labels current. A pure label parser and an evidence-based matcher run over an index built off the main actor. The browser then shows precomputed results.

**Tech Stack:** SwiftUI, Swift 6, XCTest, Xcode 26.0.1. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-28-find-games-design.md`

## Global Constraints
- Deployment target iOS 17.0; Swift 6; no new packages.
- Never put credentials, provider hostnames or account names in code, tests, logs or commits.
- Do not edit `WatchView.swift` player surface code (`KSPlayerSurface`, `GameDayPlayerSurface`), `Info.plist` or release files.
- No whole-catalog work (about 39,000 channels) on the main actor.
- The Xcode project lists files explicitly: a new Swift file needs PBXBuildFile, PBXFileReference, group and Sources entries, following the existing `A1…`/`B1…` ID pattern.
- Saved login, disabled categories and guide sources must survive the update. Old cached JSON must still decode.
- Red/green TDD; commit after each task. Workers never push to `origin`; the coordinator publishes.

## Review Focus
1. Provider answers with an empty or failed list: the current list stays (Task 1).
2. Owner disconnects or switches login during a refresh: the late result is discarded (Task 1).
3. Same two teams meet again weeks later, or on consecutive days: the old label is not matched (Task 3).
4. Label has no year around New Year: "Dec 31" read on Jan 1 is yesterday, not next year (Task 3).
5. Two teams share a city or word (Jets/Giants, Miami, "Texas" inside "Texas Tech"): no cross-match (Task 4).

---

# Phase 1: Fresh channels

### Task 1: Silent catalog refresh
**Files:** Modify `GameDay/ProviderModels.swift`, `GameDay/AppModel.swift`, `GameDay/RootView.swift`, `GameDay/MainTabView.swift` (triggers only). Create `GameDay/CatalogRefresh.swift`, `GameDayTests/CatalogRefreshTests.swift`.

**Produces:**
- `LiveChannel.epgChannelID: String?` (`epg_channel_id`, empty string becomes nil), `LiveChannel.addedTimestamp: Int?` (`added`, number or string), `var labelUpdatedAt: Date?`. New init parameters default to nil.
- `enum CatalogRefreshPolicy { static let maximumAge: TimeInterval = 1800; static func isStale(fetchedAt: Date?, now: Date) -> Bool }`
- `struct CatalogSnapshot: Sendable { categories, channels, categoryNames, channelCounts, searchIndex }` with `static func build(categories:channels:) -> CatalogSnapshot` (sorts and indexes; callable off the main actor)
- `enum CatalogMerge { static func accept(newCategories: [LiveCategory]?, newChannels: [LiveChannel]?, current: (categories: [LiveCategory], channels: [LiveChannel])) -> (categories: [LiveCategory], channels: [LiveChannel])? }`
- `AppModel.refreshCatalog(force: Bool = false) async`, `@Published private(set) var catalogRefreshing: Bool`, `catalogFetchedAt: Date?`, `catalogRefreshError: String?`

- [ ] Failing tests: `testStaleAfterThirtyMinutes` (1,799 s false; 1,800 s true; nil true; a future date true), `testChannelDecodesGuideIDAndUpdateTime` (`"added":"1798416000"` and numeric), `testOldCachedChannelStillDecodes` (JSON without either key), `testEmptyChannelsAreRejected` and `testFailedChannelsAreRejected` (`accept` returns nil), `testMissingCategoriesKeepCurrentOnes`, `testSnapshotSortsAndIndexes`.
- [ ] Run; expect compile failure for the missing names.
- [ ] Implement. `CachedProviderCatalog` gains optional `fetchedAt`. A refresh never changes `phase`, allows one run at a time, captures the credentials at start and discards the result if they differ at the end. Validation of the account is not repeated. After install, rebuild guide indexes.
- [ ] Triggers: after a cached restore; `scenePhase == .active`; the existing 300-second loop in `FindGamesView`; `.refreshable` with `force: true` alongside schedules (concurrently).
- [ ] Run the new tests, then the full suite; expect all to pass. Commit.

### Task 2: Smart Disable follows new labels
**Files:** Modify `GameDay/SportsFeatures.swift`, `GameDay/AppModel.swift`. Create `GameDayTests/SmartSelectionRefreshTests.swift`.

**Produces:** `enum SmartSelectionRefresh { static func inferredOverrides(excluded: Set<Int>, channels: [LiveChannel], categories: [LiveCategory], config: SmartSelectionConfig) -> Set<String>; static func recompute(channels: [LiveChannel], categories: [LiveCategory], config: SmartSelectionConfig, overriddenCategoryIDs: Set<String>) -> Set<Int> }`

- [ ] Failing tests: `testRelabeledSlotBecomesIncluded` (":Disney+ USA 35" excluded; relabeled "NFL: Giants vs Lions" included), `testReenabledCategoryStaysIncluded`, `testOverridesInferredFromSavedState` (a category the config would exclude but with no excluded IDs is an override; one with excluded IDs is not), `testNoSmartSelectionStaysOff` (empty saved exclusions: nothing becomes excluded).
- [ ] Run; expect failure. Implement: persist `smartOverrideCategoryIDs`; infer once from the pre-refresh catalog when the key is absent; `setCategory(enabled: true)` adds an override; applying a new Smart Disable clears overrides; undo restores the previous overrides too. Compute off the main actor.
- [ ] Full suite passes. Commit.

### Task 2b: Imported playlists never freeze event names
**Why:** a saved curated playlist stores a name for every channel, and that name currently replaces the provider's. In a real October playlist, 805 of 806 matchup names (such as `NFL | 05 - 1pm Bengals at Dolphins`) sat under placeholder guide IDs (`dummy-4841`). They stay wrong until the playlist is imported again.

**Files:** Modify `GameDay/GuideService.swift`, `GameDay/AppModel.swift`. Create `GameDayTests/GuideNamePolicyTests.swift`.

**Produces:** `enum GuideNamePolicy { static func usesProviderName(tvgID: String?, importedName: String) -> Bool }`

- [ ] Failing tests: `testPlaceholderIDUsesProviderName` (`dummy-4841`, `DUMMY-1`), `testMissingIDUsesProviderName` (nil, empty), `testMatchupNameUsesProviderName` (`NCAAF 01: NC State at Wake Forest 7:30pm` with ID `ESPN(ESPN).us`; also `vs`, `vs.`, `v`, ` @ `), `testOrdinaryChannelKeepsImportedName` (`nflnetwork.us` / `NFL Network`; `WANF` station name).
- [ ] Implement. When true: `displayName(for:)`, the search index and the text used for matching take the provider's live name and never the imported one. Imported logo and group still apply. The policy result is computed off the main actor with the guide indexes.
- [ ] Full suite passes. Commit.

---

# Phase 2: Better matching

### Task 3: Channel label parser
**Files:** Create `GameDay/ChannelLabel.swift`, `GameDayTests/ChannelLabelTests.swift`.

**Produces:**
- `struct ChannelSlot: Hashable, Sendable { let series: String; let number: Int }`
- `enum LabelDate: Hashable, Sendable { case instantAsUTC(Date); case day(year: Int, month: Int, day: Int) }`
- `struct ChannelLabel: Hashable, Sendable { let raw: String; let slot: ChannelSlot?; let eventText: String?; let date: LabelDate?; let hasEnded: Bool; let isPlaceholder: Bool; func fits(eventStart: Date, labelUpdatedAt: Date?) -> Bool }`
- `enum ChannelLabelParser { static func parse(_ name: String, labelUpdatedAt: Date?, now: Date) -> ChannelLabel }`
- `func slotDisplayName(labelUpdatedAt: Date?, now: Date) -> String?` on `ChannelLabel`

**Rules for `fits`:** ended or placeholder: false. `instantAsUTC` (the printed clock time read as UTC, since zones vary): within 14 hours of the start. `day`: within one day of the start's day in America/New_York. No date: true if `labelUpdatedAt` is nil or no more than 8 days before the start. A missing year is whichever makes the date nearest to `labelUpdatedAt ?? now`.

- [ ] Failing tests, one per real format:

| Label | Expected |
|---|---|
| `NFL  \| 01 -` | slot NFL 1, placeholder |
| `NFL  \| 16 - MNF 8:15pm Giants at Lions` | slot NFL 16, text contains `Giants at Lions`, no date |
| `NFL Game Pass 1 : Tampa Bay Buccaneers @ Atlanta Falcons 1:00 PM` | slot NFL Game Pass 1, no date |
| `NFL Game Pass 11 :` / `NCAAF 17:` / `:Disney+ USA  35` / `RugbyPass 04ⓧ: No Scheduled Event` | placeholder |
| `Atlanta Falcons vs Tampa Bay Buccaneers @ Dec 27 1:00 PM :Fubo Canada  09` | instant 2026-12-27 13:00, slot Fubo Canada 9 |
| `Jaguars vs Cowboys @ Dec 27 19:00 PM :Peacock Event  04` | instant 19:00 (invalid PM ignored) |
| `Carolina Panthers vs Pittsburgh Steelers @ Dec 27 13:00 :FOX ONE  12` | instant 13:00 |
| `TOD EV 30\|  NFL: Las Vegas Raiders vs Denver Broncos - Arabic Audio \| beIN SPORTS 8 AR (2026-12-20 21:05:00)` | instant 2026-12-20 21:05 |
| `NZ-DAZN 18 HD (D): NFL Game Pass\| Falcons @ Buccaneers\| Sun 27 Oct 17:00` | instant Oct 27 17:00 |
| `RugbyPass 02ⓧ: Wales v Argentina \| Sun 9th Nov 3:10PM UK` | instant Nov 9 15:10 |
| `End \| Buccaneers vs. Falcons \| all \| PRIME-CA` | ended |
| `NHL \| 01 - 2pm Golden Knights @ Wild` | slot NHL 1, no date |
| `US ESPN` / `NFL \| 49ERS` / `FOX SPORTS 1` | not a placeholder; no date |

- [ ] Also: `testRematchWeeksLaterDoesNotFit` (undated label updated 21 days before the start), `testPreviousDayInSeriesDoesNotFit` (label Jun 9 7:00 PM; start Jun 10 23:00Z… Jun 11 23:00Z does not fit), `testNewYearRollover` (`Dec 31 8:00 PM`, updated 2027-01-01 02:00Z, is 2026), `testSlotDisplayName` (`NFL 16 · Giants at Lions`; blank or stale dated slot: `NFL 01 · No game assigned`, number zero-padded to two digits; non-slot: nil).
- [ ] Implement; tests pass; commit.

### Task 4: Evidence-based matcher and index
**Files:** Create `GameDay/GameMatcher.swift`, `GameDayTests/GameMatcherTests.swift`, `GameDayTests/SundaySlateFixture.swift`. Modify `GameDay/SportsFeatures.swift` (remove `SportsMatcher`, extend `MatchedFeed`), `GameDay/AppModel.swift`, `GameDayTests/ProviderModelsTests.swift` (use the new API).

**Consumes:** `ChannelLabel`, `ChannelLabelParser` (Task 3); `LiveChannel.labelUpdatedAt` (Task 1).

**Produces:**
- `enum FeedTier: Int, Comparable, Sendable { case possible, likely, confirmed }`
- `MatchedFeed` gains `tier: FeedTier`; keeps `channel`, `confidence`, `reason`
- `struct MatchChannel: Sendable { let channel: LiveChannel; let categoryName: String; let guideTitle: String? }`
- `struct ChannelMatchIndex: Sendable { init(channels: [MatchChannel], programmes: [Int: [GuideProgramme]], now: Date); func feeds(for event: SportsEvent, among events: [SportsEvent], preferredCountries: Set<String>) -> [MatchedFeed] }`
- `AppModel.feedMatches: [String: [MatchedFeed]]` (published, by event ID, for visible events starting within 24 hours or live); `matchedFeeds(for:)` keeps its signature

**Rules:** tiers, rejections and ranking exactly as the spec's Matching section. Full names, short names and nicknames match as whole phrases; when one candidate team name is a prefix of a longer team name present in the label ("Texas" in "Texas Tech"), it does not count. Abbreviations, including two-letter ones, count only on both sides of a versus separator (`vs`, `v`, `@`, `at`, `-`) as in `NYG @ DET`. Guide evidence uses programmes overlapping start −30 min to start +3 h, title and subtitle and description. Local stations are labels with a network, a team name and call letters, such as `|US| NFL TEAMS: CBS Bills Giants Jets (WCBS) New York NY`. A label whose own text names a different sport is rejected; category sport is used only when the label names none. Use an inverted token index, not a scan per event.

- [ ] Fixture: the nine Dec 27 2026 NFL games (from the spec's snapshot: TB@ATL CBS, LAC@MIA Fox, ARI@NO Fox, NE@NYJ CBS, CAR@PIT Fox, CLE@BAL CBS at 18:00Z; TEN@LV Fox 21:05Z; SF@KC CBS 21:25Z; JAX@DAL NBC 01:20Z next day) with the labels supplied in the task brief.
- [ ] Failing tests: `testSundaySlateFirstFeedIsUSGamePass` (all nine), `testSundaySlateHasNoCrossGameFeeds`, `testEndedAndWrongDateFeedsAreRejected`, `testCaribbeanChannelsDoNotMatchPanthers`, `testLocalStationMatchesListedNetwork` (WCBS is likely for NE@NYJ on CBS; FOX Falcons WAGA is not likely for TB@ATL on CBS), `testSharedNetworkIsNotLikelyForSimultaneousGames` (plain `US CBS` with three CBS games), `testExclusiveNationalNetworkIsLikely` (`US ESPN`, one ESPN game), `testStreamingServiceIsNotNetworkEvidence` (ESPN+), `testTexasDoesNotMatchTexasTech`, `testJetsStationDoesNotConfirmGiantsGame`, `testAbbreviationsNeedVersus`, `testGuideNamesBothTeamsAtGameTime` and `testGuideOutsideWindowIgnored`, `testPreferredCountryThenEnglishThenQuality`, `testIndexHandlesFullCatalog` (40,000 channels, 300 events, under 5 s in the simulator).
- [ ] Implement; index and `feedMatches` rebuild off the main actor after a catalog, guide or schedule change, dropping superseded results. `displayName(for:)` prefers `slotDisplayName`, then guide name, then the provider name. Search still matches the raw label.
- [ ] Full suite passes. Commit.

### Task 5: Provider guide
**Files:** Create `GameDay/ProviderGuide.swift`, `GameDayTests/ProviderGuideTests.swift`. Modify `GameDay/ProviderModels.swift`, `GameDay/GuideService.swift` (reuse parser), `GameDay/AppModel.swift`.

**Produces:** `ProviderCredentials.guideURL() throws -> URL` (`xmltv.php`), `actor ProviderGuideStore { func load(providerID: String) -> ProviderGuideCache?; func refresh(credentials: ProviderCredentials, providerID: String, channelIDs: Set<String>, allowsExpensiveNetwork: Bool) async throws -> ProviderGuideCache }`, `struct ProviderGuideCache: Codable, Sendable { let providerID: String; let fetchedAt: Date; let programmes: [GuideProgramme] }`, `AppModel.providerGuideStatus: String`

- [ ] Failing tests: `testGuideURL`, `testChannelIDsMatchCaseInsensitively` (`ESPN.us` and `espn.us`), `testImportedGuideWinsOverProviderGuide`, `testRefreshDueAfterTwelveHours`, `testDescriptionsAreTrimmedTo300Characters`.
- [ ] Implement: download to a temporary file, parse as a stream off the main actor, keep enabled channels only, delete the temporary file, never log the URL. A failure keeps the old cache. Disconnect deletes it.
- [ ] Full suite passes. Commit.

---

# Phase 3: Faster finding

### Task 6: Leagues, favorites and sections (data)
**Files:** Create `GameDay/GameBrowser.swift`, `GameDayTests/GameBrowserTests.swift`. Modify `GameDay/ScheduleService.swift`, `GameDay/SportsFeatures.swift`, `GameDay/AppModel.swift`.

**Produces:** `Sport.ncaab = "NCAAB"`, `Sport.ufc = "UFC"`; `struct FavoriteTeam: Codable, Hashable, Sendable { let sport: Sport; let name: String }`; `struct GameSection: Identifiable, Sendable { let id: String; let title: String; let events: [SportsEvent] }`; `enum GameSections { static func build(events: [SportsEvent], favorites: Set<FavoriteTeam>, matches: [String: [MatchedFeed]], now: Date, calendar: Calendar) -> [GameSection] }`; `AppModel.favorites`, `toggleFavorite(_:)`

- [ ] Failing tests: `testSectionOrder` (Favorites, Live Now, Starting Soon, then kickoff groups such as `Sun 1:00 PM · 6 games`), `testEventAppearsOnce`, `testGamesWithConfirmedFeedsComeFirstWithinSection`, `testUFCCardParsesWithoutTeams`, `testNewSportsAddedToSavedSmartConfigOnce`, `testScheduleCacheMovesToFile` (old UserDefaults value is read once, then removed).
- [ ] Implement. College basketball: `basketball/mens-college-basketball`, `groups=50`. UFC: `mma/ufc`, one event per card. Women's games (`NCAAW`, `(W)`, `Women`) never match men's events.
- [ ] Full suite passes. Commit.

### Task 7: Browser and game screens (UI, Sonnet with frontend-design)
**Files:** Modify `GameDay/MainTabView.swift`, `EventWatchView` in `GameDay/WatchView.swift` (not the player surface). May split views into new files.

**Consumes:** `GameSections`, `feedMatches`, `FeedTier`, `favorites`, `catalogFetchedAt`, `catalogRefreshError`, `providerGuideStatus`, `refreshCatalog(force:)`.

- [ ] Sectioned game list; matchup, score or time, network, and feed status ("Feed ready", "Likely feed", "No feed yet"); star to favorite a team.
- [ ] Game screen: best feed selected with a Play button, backups below, "Other Possibilities" collapsed. No automatic playback, since the account allows one connection.
- [ ] Settings → Connections: "Channel list updated …", refresh button, error text; provider guide status in TV Guide.
- [ ] VoiceOver labels, Dynamic Type at the largest size, 44-point targets. Simulator screenshots of each screen with `--gameday-demo` data covering an eight-game 1 PM slate.
- [ ] Full suite passes. Commit.

## Final verification
- [ ] Full suite and an unsigned Release archive on the Mac.
- [ ] Whole-branch review against the spec.
- [ ] After each phase passes review, the coordinator raises the version and build, pushes `main` and a version-only tag, and confirms the published feed, so the owner can test through FlareStore.
