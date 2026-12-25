<!-- SPDX-License-Identifier: Apache-2.0 -->
# What is recorded of how the app is used

Settings → Usage recording, off until it is turned on (the owner, 2026-12-25: "I would like to record the steps, taps,
drags, position of the fingers etc. whilst using the app. I think that would be good data to have for the next usability
study"). `App/Tonalite/UsageLog.swift` writes it, and nothing sends it: Settings shares the files as one, or deletes them.
They are also in Files, under Tonalité, Usage: `usage-<yyyymmdd>.jsonl`, named for the day the recording began.

A line of JSON each, with `t`, seconds since 1970, and `kind`:

| `kind` | When | With |
|---|---|---|
| `on`, `off` | It is turned on, or the app starts with it on; it is turned off | `on`: `date`, `build` (Settings' own line), `system`, `hand`, `type` (the text size) |
| `screen` | A finger comes down on another screen than the last one's | `screen` (the titles, from the page to the sheet on top), `width`, `height` in points |
| `finger` | A finger leaves the glass; `t` is when it came down | `n` (its number), `did` (`tap`; `hold` from half a second; `drag` from 10 points), `seconds`, `on` (the control's identifier in the code, where it has one), `screen`, `path`, `fingers` (the most down at once, over one), `cancelled` (iOS took the touch) |
| `edit`, `undo`, `redo` | A step of a photo's edit | `what` ("Exposure +0.30 EV") |

`path` is a list of [seconds since it came down, x, y, the finger's radius], in points from the window's top left; a finger
at rest adds none. What is typed is not there: the keyboard is another window's. A control's identifier may hold a file's name.

A control is known to it by `identified("photo.flash")`, which is `accessibilityIdentifier` and, while recording, an empty view
behind the control with the name on it. SwiftUI keeps its own names for VoiceOver. A new control that should be told apart in a
study needs `identified`.
