# Mirrolit

A multi-language e-book reader that shows a book's original text alongside a live translation.

## Language

### Reading

**Paragraph**:
One entry of a chapter's text, numbered from 0 within its chapter. Chapter mastheads and illustrations are not paragraphs.
_Avoid_: item, line, block

**Reading position**:
Where the reader is in a book: a chapter, a paragraph within it, and a pixel offset into that paragraph. It names the first paragraph at least partly visible at the top of the screen; everything the app remembers about "where you are" (progress, bookmarks, the continue-reading excerpt) is a Reading position.
_Avoid_: scroll position, item index, anchor, current paragraph (in the iOS list's code "anchoring" means putting the row on top back after rows change, not a Reading position)

**Layout**:
Which text of a book is which Paragraph: the numbering one version of the parsers gives it. Saved numbers mean something only together with the Layout they were saved in.
_Avoid_: format, parser version, page layout

**Carrying over**:
Rewriting what the reader saved in a book (Reading position, Bookmarks, notes, saved words) from the Layout it was saved in to today's, so that it is on the same text. It happens once per book, when the book is first opened after the update.
_Avoid_: migration (that is the database's), conversion, sync

**Bookmark**:
A Reading position the reader saved on purpose. It always opens at the start of its paragraph.
_Avoid_: mark, saved position

**Jump**:
A move of the text to a place the app chose: the saved Reading position when a book opens, a chapter, a Bookmark, or the same place after the layout changed. The reader's own scrolling is never a Jump.
_Avoid_: scroll to, navigation, seek

**Hold**:
The time after a Jump during which its target is kept at the top of the screen while the text around it settles. It ends when the reader scrolls, when another Jump replaces it, or after 10 seconds.
_Avoid_: lock, pin, freeze

**Visible range**:
The first and the last paragraph at least partly on screen. It decides what is translated next; it is never saved.
_Avoid_: viewport, visible items

**End of book**:
The state of having scrolled to the last line of the book. It lasts until the reader scrolls back from there, and a smaller screen area alone does not end it. Reaching it shows 100 % and marks the book finished; leaving it does not undo "finished".
_Avoid_: bottom, last page

**Flush**:
Reporting the Reading position on screen at once instead of shortly after scrolling stops: when the reader leaves the book or the app, and when the Bookmarks open.
_Avoid_: sync, force save

### Library

**Removed book**:
A book the reader deleted without ticking "Also delete my reading progress, bookmarks and notes". It is not in the library: no list shows it, it does not count toward the free-tier limit, and adding it again needs a free slot. Its Reading position, progress, bookmarks and notes are kept and return when the same book is added again.
_Avoid_: archived book, hidden book, soft-deleted book

**Same book**:
Files with identical content are one book, whichever folder or app the reader picked them from. Adding the Same book under another location never makes a second card: a book in the library stays one book, and a Removed book comes back with its Reading position, progress, bookmarks and notes, exactly as if it had been added from where it was before.
_Avoid_: duplicate, copy, same file
