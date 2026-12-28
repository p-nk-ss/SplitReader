# The iOS reader list has one writer of its offset; its reports are a value-level module, and a flush is a call

The iOS reader list both moves the text (jumps, holds, keeping the row on top when rows change) and tells the app where the reader is (the Reading position, the Visible range, the End of book). Both used to share one state, the reports could be tested only through a real list in a window, and "report your place now" was a counter the list noticed at SwiftUI's next update, so a reading session's end and the Bookmarks toggle read a place up to 300 ms old. We keep these rules:

- **One writer.** The list's content offset is set only by `setOffset`: for a Jump, for its Hold, and to put the row on top back after rows change. Every move to a place is a Jump.
- **One conversion.** Rows become Reading positions, and back, only through `BookItemIndex` (ADR 0001).
- **Reports are values.** The list decides whether it can observe its place and what is on top, since that needs the layout, and hands over an observation. `ReaderListReports`, which knows nothing of the screen, decides what is reported and when.
- **A Flush is a call.** The open reader calls its list directly and has the place on top when the call returns, before a session ends or the Bookmarks sheet reads it.

A Jump stays a value the list picks up at SwiftUI's next update (`pendingJump`): it may be asked for before the list exists. We did not split the list itself in two: the part that writes the offset is the most fragile code in the reader, and splitting it would gain little.

## Consequences

- A reporting rule is tested as values with a manual clock; tests with a real list keep the wiring and what the list observes.
- While a Jump waits for the list, the open reader asks for no Flush: its place is already the Jump's target, and the list still shows the place being left. A list taken off the screen before it picked the Jump up still reports the place it shows.
- A Flush covers the Reading position only. The Visible range and the End of book keep their own timing.
