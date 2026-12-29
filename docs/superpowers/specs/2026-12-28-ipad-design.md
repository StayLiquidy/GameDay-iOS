# iPad support design

Date: 2026-12-28. Release: 0.16 (build 23). Approved by the owner in conversation on this date.

## Intent
The owner watches on an iPad too, and on a Sunday switches between many games. Today GameDay is an iPhone-only app, so an iPad runs it in a phone-sized window. On iPad the game list should stay beside the video, so switching games is one tap.

## Goals
- A native iPad app: full display, any orientation, any window size, iPadOS 17 or later.
- Side by side when there is room: games on the left, the chosen game on the right.
- Portrait and small windows work like the iPhone: the list, then the game.
- Full screen works in any orientation, with one tap to return.
- The stream keeps playing when the iPad is rotated, the window is resized, or full screen is turned on or off.
- Login, Categories and Settings are comfortable to read on a wide display.

## Non-goals
- Two games at once. The account allows one connection.
- iPadOS 16 or older, Mac Catalyst, several app windows, keyboard shortcuts.
- Changes to matching, sections, or which games are listed.

## Must not happen
- Any change to how the iPhone app looks or behaves. Large iPhones report a regular width in landscape: they must not get the iPad layout.
- Two streams open together, or a stream still playing after its game is off screen.
- Losing the video on rotation.

## Approaches
1. **One container that sizes two panes (chosen).** The list and the watch pane are always in the view tree, and a small tested function decides their widths. The player keeps its identity through rotation, resizing and full screen.
2. `NavigationSplitView`. Standard, but it rebuilds the detail when it collapses, which would stop the video in portrait or in a resized window, and it hides the list by its own rules.
3. The iPhone layout enlarged. Simplest, but every switch goes back through the list. The owner preferred side by side.

## Behavior
- **Side by side** when the window is at least 960 points wide and wider than it is tall. The list is 34% of the width, between 320 and 400 points.
- **Otherwise** the list fills the window. Choosing a game shows it over the full window with a Back button. Going back stops the stream, as on iPhone.
- With nothing chosen, the right side says to pick a game.
- **Switching while watching:** choosing another game stops the current stream. If the new game has a confirmed feed, it starts at once, because the owner is already watching. In every other case playback still waits for Play.
- Choosing the game that is already open does nothing.
- Choosing a channel in Channels mode opens it the same way, and it waits for Play.
- **Full screen** hides the list, bars, status bar and home indicator. It ends when playback stops. The app never forces an iPad to rotate.
- The chosen row is visibly selected, and not by color alone for VoiceOver.
- Text that says "this iPhone" says "this iPad" on iPad.

## Left to the builder
Visual details of the selected row and the empty right side, reading widths for forms, and how the screens adapt to the iPadOS 18 and 26 top tab bar.
