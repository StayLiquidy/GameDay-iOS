# Finding the right channel for a game: design

## Why
On an NFL Sunday with many 1 PM ET kickoffs, some games are easy to find and others are not. The owner wants to open the app, tap a game and be watching the right feed without flipping through mislabeled channels.

## What was measured (live provider, Dec 28 2026)
- The app downloads the channel list at login and never again. The provider relabels about 2,000 channels a day, so numbered channels ("NFL | 01") keep old names on the phone.
- For all six 1 PM games on Dec 27, 5 to 14 channels named both teams, including one US "NFL Game Pass N" slot each. The data was there; the phone had old labels.
- Matches of equal confidence sort alphabetically, so foreign and finished feeds outrank the US one.
- 1,262 of 2,069 dated labels are from before Dec 26. The app ignores dates.
- Three-letter abbreviations match unrelated text: "CAR -" (Caribbean) made 374 one-team rows for one Panthers game.
- A saved curated playlist (EPGenius) overrides provider names. In the October copy, 752 names advertise a matchup and only 203 still resemble today's label. Its guide file is rebuilt every four hours, but event channels use placeholder IDs with no real listings.
- The provider's XMLTV guide (about 2,700 channels) and ESPN's listed networks are unused.

## Goals
1. Labels on the phone are at most 30 minutes behind the provider whenever the app is in use.
2. For every game with a correctly labeled channel, the first feed offered is a preferred-country feed for that game.
3. No feed for a different game, date or finished event is offered as a match.
4. Live and imminent games, and favorite teams, are reachable without scrolling or searching.

## Non-goals
Any server component; stream probing (the account allows one connection); player changes.

## Anti-goals
Typing or launch freezes; losing the login or category choices; confident wrong matches.

## Approaches considered
- **On the phone (chosen).** The list downloads in seconds and is freshest when the app opens. No second place holds the login.
- **Home server or scheduled job that publishes a corrected guide.** Works while the phone is asleep, but holds the login, needs upkeep, and is still stale unless the phone also refreshes.
- **Rely on imported EPGs only.** Numbered event channels have no guide IDs, so this cannot fix them.

## Behavior
**Fresh channels.** Refresh silently on launch, on returning to the app, every five minutes while browsing if older than 30 minutes, and on pull-to-refresh. Failure or an empty answer keeps the current list. Smart Disable is recalculated for new labels; categories the owner turned back on stay on.

**Matching.** Evidence, strongest first:
1. Confirmed: label names both teams and its date fits; or the guide names both teams at game time.
2. Likely: a local station that carries the listed network and is labeled for one of the two teams; or a national channel for the listed network when no other game in that league has that network within three hours.
3. Other possibilities: one team only, same sport.

Rejected: wrong date, finished ("End |"), empty slot, different sport. Multi-event services (ESPN+, League Pass, Prime, Peacock, Paramount+, FloSports and similar) never count as a network match.

Within a tier: preferred country, then English, then advertised quality, then name.

**Numbered channels** show the current game ("NFL 16 · Giants at Lions") or "NFL 01 · No game assigned".

**Provider guide** comes from the same login the user already entered, so any Xtream provider gets its own guide with no list to maintain. It is used automatically below any imported guide. Imported playlists become optional: they still add names, logos and listings for ordinary channels, but never name event channels. Automatic downloads happen on Wi-Fi only, at most every 12 hours; manual refresh works on any network.

**Browsing.** Sections: Favorites, Live Now, Starting Soon (three hours), then by kickoff time. Rows show whether a feed was found. A game opens with its best feed selected, backups below, and Other Possibilities collapsed. Adds men's college basketball and UFC.

## Releases
Each phase that passes review is published to the public GitHub repository as a normal version, so the owner can test it through FlareStore.

## Constraints
iOS 17.0, Swift 6, no new dependencies, lilac/dark gray theme, ESPN remains the only source of game listings. No credentials or provider names in code, tests or docs. Existing player behavior is untouched.

## Left to the builder
Internal structure, exact copy beyond that quoted here, layout details within the theme.
