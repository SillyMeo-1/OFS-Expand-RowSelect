# [OFS Expand] RowSelect - row-limited drag selection

**Version 0.1.1** - a **Lua extension plugin for OpenFunscripter 3.x** that keeps only one row
of script points when you drag-select: the row the playhead is parked on.

![How RowSelect decides which row to keep](images/how-it-works.png)

OFS turns a left-drag into a plain time range and selects every point inside it, so dragging
over a stroke brings both the upper and the lower row along. RowSelect drops the other row
before you edit anything, so moving, equalizing or deleting a selection only touches the points
you meant.

![Demo](images/demo.gif)

## Features

- **One-row drag selection.** The row comes from the point under the playhead: click a point of
  that row, then drag the time range - only that row stays selected. The same row keeps working
  for as many drags as you like.
- **Two match rules.** `Same height` keeps points within `+-5` position units of the row (so
  neighbouring rows such as 65 and 80 stay apart); `Peak / trough` keeps local maxima or minima
  for scripts whose rows are not a constant height. The tolerance is adjustable in the window.
- **No special mode for select-all.** With the playhead off a point the extension does nothing
  and a drag is exactly the stock OFS select-all, so nothing changes for that kind of work.
- **Numpad position writes cover the whole selection.** Press numpad `0`-`9` (or `/` for 100)
  with points selected and every selected point takes that position; the single point OFS writes
  under the playhead is put back. No key rebinding needed.
- **Bilingual window.** English by default, the first combo switches to Chinese.
- **One undo step per write.** Only the selection changes - no action is moved, retimed or
  deleted.

## Install

Copy the `RowSelect` folder (or just `main.lua`) to:

```
%APPDATA%\OFS\OFS3_data\extensions\RowSelect\main.lua
```

Or run `install.bat`, which copies `main.lua` and `README.md` there for you.

Then open OpenFunscripter, go to **Extensions -> RowSelect**, tick **Enabled** and **Show window**.
The window header has a **Reload** button (dev mode) for picking up a new `main.lua`.

## Usage

1. Click a point of the row you want. OFS snaps the playhead exactly onto that point, which is
   all the extension needs.
2. Drag the time range as usual.
3. Only the points of that row stay selected.

The window shows what it decided: `Point under playhead: pos 80`, or
`Playhead not on a point: no row filter`. If the playhead is not exactly on a point, the drag is
the normal full-height selection - double-click an empty spot in the timeline to move the
playhead off a point when you want that.

## Interface

| Chinese UI | English UI |
| --- | --- |
| ![Chinese UI](images/ui-chinese.png) | ![English UI](images/ui-english.png) |

## Settings

| Setting | Default | Meaning |
| --- | --- | --- |
| Filter by row | on | Turn the whole filter off/on |
| Detect numpad | on | Turn numpad `0`-`9` / `/` writes into selection writes |
| Match rule | Same height | `Same height` keeps points within the position tolerance of the row; `Peak / trough` keeps local maxima / minima of the selection |
| Pos tolerance | 5 | `Same height` reach in position units (1-100) |

**Apply to selection** filters the selection that already exists without waiting for another drag.
The last action is reported under the button (`kept 42 / 120 points`) and also written to the
extension log (`Extensions -> Show logs`).

## How it works

1. **What OFS does with a drag.** `ScriptTimeline::handleTimelineClicks` starts a selection on
   left mouse down and releases it through `Funscript::SelectTime(from, to)`. The box is the full
   height of the timeline and every action whose *time* falls inside the range gets selected -
   the vertical mouse position is never used.
2. **Where the row comes from.** The extension polls the active script through the extension API
   (`ofs.ActiveIdx`, `ofs.Script`, `player.CurrentTime`). The row is the action whose time equals
   the playhead: clicking a script point calls `player->SetPositionExact(action.atS)`, so the
   playhead lands exactly on that action (checked at 0.6 ms, scaled by the timestamp because
   action times are float32 seconds). That action's `pos` is the row to keep.
3. **What survives.** `Same height` keeps selected points with `|pos - rowPos| <= tolerance`
   (default 5). `Peak / trough` compares each selected point with its neighbours and keeps local
   maxima when the playhead point is a maximum, local minima when it is a minimum.
4. **How the selection is rewritten.** New selections are recognised by polling
   `script:selectedIndices()` every 0.12 s (slower on very long scripts). Unwanted points get
   `selected = false` and the result is written back with `script:commit()`, the only write path
   the API offers. That is one undo step; no action is moved, retimed or deleted.
5. **When nothing happens.** Playback is running, the playhead is not exactly on a point, the
   selection has fewer than three points, or the row would remove every selected point.
6. **The numpad.** Stock OFS binds numpad `0`-`9` and `/` to `addEditAction`: it replaces (or
   creates) the action under the playhead and ignores the selection. The extension watches for
   that write - an action that now sits exactly at `player.CurrentTime()` with a multiple-of-ten
   position, while at least two points are selected and the playhead has not moved - reverts it
   (restores the edited action, or removes the created one) and applies the position to the whole
   selection instead. The script is re-read from a fresh snapshot before every write, so the
   curve data is never taken from a stale copy.

## Notes

- Writing a selection needs `script:commit()`, which also marks the script as modified even though
  only the selection changed; `Ctrl+Z` steps back through those writes.
- Numpad detection assumes the normal scripting mode. Alternating and dynamic-injection modes
  change the written position, so such presses are treated as stock behaviour.
- The Chinese UI needs an active OFS translation pack, because the font atlas only carries the
  glyphs of the active language; the window starts in English so it is readable either way.