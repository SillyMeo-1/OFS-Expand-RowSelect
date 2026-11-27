RowSelect 0.1.1 - first public release

A Lua extension plugin for OpenFunscripter 3.x that keeps only one row of script
points when you drag-select.

* The row is taken from the point the playhead sits on: click a point of the row
  (OFS snaps the playhead exactly onto it), then drag the time range. Points of
  the other row are dropped before anything is edited.
* Playhead not exactly on a point, video playing, or fewer than three selected
  points: the extension stays out of the way and the drag is the stock OFS
  select-all.
* Match rule "Same height" keeps points within +-5 position units of the row by
  default (adjustable), so neighbouring rows such as 65 and 80 stay apart.
  Match rule "Peak / trough" keeps local maxima or minima for scripts whose rows
  are not a constant height.
* Numpad position writes (0-9 and /) apply to the whole selection instead of the
  single action under the playhead - no key rebinding needed. The position OFS
  writes under the playhead is put back afterwards.
* Bilingual window (English / Chinese), one undo step per write.

Install: copy the RowSelect folder to
%APPDATA%\OFS\OFS3_data\extensions\RowSelect or run install.bat, then enable it
under Extensions in OpenFunscripter.