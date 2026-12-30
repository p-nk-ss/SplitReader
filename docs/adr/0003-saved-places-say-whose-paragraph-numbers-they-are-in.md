# On Android every store of paragraph numbers says whose numbers they are, and is carried over by itself

A Reading position names a paragraph by its number (ADR 0001), so a parser that puts a chapter's quotes where the book has them, or reads text that was dropped, changes what every saved number means. The release after versionCode 32 does both. We carry each book's saved numbers over once, when it is first opened: the parse itself says where every paragraph of versionCode 32 is now (`Book.earlier`), derived from the reading rules and never by comparing texts.

The place is in SharedPreferences, the bookmarks, notes and saved words are in Room, and no transaction covers both. So neither store trusts the other:

- **A mark beside the numbers, in the same write.** The place has `place_layout_<uri>`, written in one commit with it; the marks in Room have `books.layoutVersion`, written in one transaction with them. A missing mark means versionCode 32. A process death or a failure leaves each store old and unmarked or new and marked, and the next open does what is left. Nothing is converted twice.
- **Whoever writes a number writes the mark.** Every place saved is marked as today's. A new library row starts at today's layout, for it has no bookmarks yet; every other write to `books` keeps the row's own. While a book's old bookmarks could not be carried over they are not shown and no new one is written among them.
- **The marks travel with the numbers** when the Same book moves to another uri, when a book is removed and comes back, and in a backup. A book that is half carried over moves as it is.
- **A failure never stops the opening.** A write that fails is reported, and tried again at the next open, or before the next bookmark or word is written. A number whose place now cannot be worked out (a fault in the parse) is not tried again, for the reader would save the old number as today's at the first scroll: the place goes to the start of its chapter, a bookmark, note or word keeps its number, and they are marked as carried over, with one report.
- **A place that was carried over is always jumped to,** the book's start too: a reader restored by Android after the update comes back where the old number was.

A place follows its paragraph and keeps its offset (unless the paragraph is part of a bigger one now, where the offset says nothing), but never past text the reader has not seen: from a quote that has moved down from the chapter's top, and from the very start of a chapter, it goes to the start of the chapter. A bookmark, a note and a saved word always follow their paragraph. Two bookmarks that come to one paragraph become the older one, two notes the later one. A number the old book did not have (its file has changed) goes to the nearest it had.

## Consequences

- The next change to paragraph numbers needs a new layout number and a way from both older ones, in the parse, or the parse of a version in between.
- A book that is never opened again keeps its old numbers and their mark; that costs nothing.
- Saved words outlive a book deleted with its reading data. Those keep the numbers of versionCode 32 with no mark to say so; nothing reads them.
- The conversion of versionCode 6 (ADR 0001) is deleted. Who updates from a version before 6 straight to this one finds each book at the start of the chapter they were in, and bookmarks a paragraph or more below where they were set.
- iOS has no released version with the old numbers and carries nothing over.
