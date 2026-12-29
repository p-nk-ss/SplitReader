# Reader list spike — findings (Phase 0, 2026-11-28)

Synthetic book: 5,000 paragraphs / 40 chapters / 51 pictures, seeded; translations arrive 0.2–8 s after a
row appears (`-lateMin s`: floor; `-lateFor c:p:s`: one paragraph's fixed delay, even with `-instant`).
Translation/original ratios reach at least ~2.65× (25:60: 52 → 138 chars; book maximum ~4.5× [once]), beyond the
brief's 0.6–1.8×: `Book.swift` appends whole sentences past the target.
iPad Pro 11-inch (M5) = side by side, iPhone 17 = stacked (iOS 26.5). Tags: **[test]** UI test,
**[once]** one-off/hand check, **[assumed]** not measured, **[sbs]/[stk]** layout.

## Decision
- **List: `UICollectionView`** (compositional, `.estimated(160)`), cells self-size in
  `preferredLayoutAttributesFitting` with the TextKit objects that draw them; inset adjustment `.never`,
  list inside the safe area: viewport top == `contentOffset.y`.
- **Text: TextKit 1** (`NSLayoutManager` in a custom `UIView`): justified, `hyphenationFactor = 1`, 24 pt
  indent, 1.4 line height, `kCTLanguageAttributeName = "en"`; one object measures, draws, hit-tests.
- **TextKit 2 was not evaluated** (see Open items). The brief's 8 UI tests + 5 added pass [test]; my SwiftUI
  attempt failed. A custom `UIView` over `NSLayoutManager` has **no system text selection**: the
  word-selection drag handles must be hand-built.

## Holding the place (Pane.swift)
1. `jump(p)`: target = row(p).minY + p.offset, clamped to `[0, contentSize − height]`; ≤ 6 synchronous
   layout + set-offset passes. 2. For ≤ 10 s every `layoutSubviews` re-applies it if off by > 0.25 pt.
3. The hold ends on `scrollViewWillBeginDragging` or the deadline, not on "offset moved by someone else"
   (Android's rule): UIKit moves `contentOffset` itself (rule 5), so with it test 2 failed [once]; hence
   system scrolls (status-bar tap, accessibility scroll) do NOT end it.
4. Any change of the list's **size** (rotation, bars) re-jumps to the position held just before it.
   Stacked: the translation pane follows the top pane with a permanent hold; not user-scrollable.
5. **Rest anchor:** two paths set it — the hold expiring (`rest = hold target`) and a user scroll ending
   (`rest = currentPosition()` in `scrollViewDidEndDragging(!decelerate)` / `DidEndDecelerating`). Every
   layout pass while not tracking/dragging/decelerating re-applies it; the next drag or jump clears it.
   Needed: when a row **straddling the top** grows, UIKit keeps its bottom edge and moves its text up by
   28 / 86 pt (taken to be the growth): −28 pt (test 9), −86 pt (test 13) on screen without the anchor.
   The hold-expiry anchor is set lazily, on the first layout pass after the deadline, and to the hold's
   target, not to where the list is at that moment.
6. A running hold saves each position (`ReaderController.positionChanged`); test 4 relies on that save.

## What the tests show, exactly
- Late growth under a held position: tests 2/7 [sbs]. Stacked, the original pane's rows never change
  height: on iPhone tests 2, 4, 7 see no late growth in the pane they read.
- **Test 9 — anchor path "hold expired"** [test][sbs]: `-instant -lateFor 25:60:14 -jump 25:60:37`;
  proves 25:60 is the top paragraph, "pending" at the first sample, "arrived" by the last (8 s). Asserts
  the **on-screen** text top (XCUITest `frame.minY`, ±1 pt) and the app-reported position (±1). With the
  anchor: 3.0 → 3.0 pt, `25:60:37` throughout (2 runs of this form: one alone, one in the full set).
  Without: 3.0 → −25.0 pt, `25:60:65` from sample 4.
- **Test 13 — anchor path "user scroll ended"** (the reading case) [test][sbs]: after the hold, one slow
  drag lifted without a fling brings 25:63 (135 → 327 chars) to the top at offset ≈31; its translation
  lands 18 s after launch, inside the 12 s sampled. Same assertions. With the anchor: 9.0 → 9.0 pt,
  `25:63:31` throughout (one 86 pt correction; 2 runs: one alone, one in the full set). Without:
  9.0 → −77.0 pt, `25:63:117`.
- **Stacked follower** (test 11) [test][stk]: `-lateFor 25:60:4`, "pending" when read right after launch,
  "arrived" at 12 s; translation pane `25:60:37`, offset = original's (±1), all 12 samples (reported only).
- **Scrolling back over rows above a far jump** (test 10) [test][sbs]: 4 slow 347 pt drags down, 4 up as
  control. Error = text travel − finger travel (XCUITest frames): down −12.4…−15.9, up +12.9…+16.4 pt
  (touch slop), no jump. Rows "still at the estimate" and UIKit compensating them were [assumed]; Plan
  1C measured otherwise: a row at the 160 pt estimate measured while wholly above the top edge (or
  straddling it) sometimes gets no adjustment from UIKit, and every row below moves by the difference
  (160 → 42 pt: 118 pt of drift). Fixed in the app's `ReaderListLayout`, which adds the missing
  adjustment through the invalidation context (never during a jump or its hold).
- **Row whose translation landed off screen** (test 12) [test][sbs]: 25:60 laid out with its placeholder,
  dragged ~1,600 pt off the top, translation lands off screen (stale cached height [assumed]); 7 drags
  back until 25:60 is on screen: each −15.9 pt, no jump; also passes without the anchor [once]. Its
  "no move at rest" check is vacuous (an off-screen arrival triggers no layout).
- Side by side, the two halves of a row share one row height (screenshots, by eye [once]).
- **Bars** (test 6): without rule 4, bars shown after the hold moved `25:60:37` to `25:59:197` [sbs,
  twice]. Rotation without rule 4 kept `25:60` [once]. Test 7 checks only "chapter 39 for 12 s", not the
  true end (clamp `39:121:≈139`) [once]. A hold-less far jump is exact with `-instant` [once].

## Seen-failing (each break reverted)
1 offset ignored → `25:60:0`. 2 hold loop removed → `25:60:65` (paragraph-only check passed, so test 2
also checks offset ±1). 3 hold kept on drag → snap back; nudge timer → "kept moving". 4 no save →
`0:0:-120`. 5, 7 only expectation breaks fail them. 6 400 pt shift on tap → `25:61`; no toggle. 8
`word(at:)` nil; word tap toggling bars. 9 anchor off (`-noRestAnchor`) → on-screen 3.0 → −25.0; delay
4 s / 30 s → the two guards. 13 anchor off → on-screen 9.0 → −77.0. 10 −40 pt push on downward drags
only → down errors +24…+27.6 while up stayed +16.4. 11 follower offset −10 → `25:60:27|25:60:37`; delay
0.01 s / 30 s → guards. 12 same downward push → +24; delay 1 s → "arrived before it left". Not seen
failing: test 12's "saw 25:60" guard and its (vacuous) at-rest check; test 13's guards.

## Measurements (Release, iPad simulator, Mac GPU — indicative only)
`-autofling` 0 → 500 at 5,000 pt/s with late translations; the display link ran at **60 Hz** (interval
1/60 s). Dropped frames: **13.4 %, 16.9 %** (2 runs while each arrival also re-rendered a hidden SwiftUI
debug element), then **9.1 %** (1 run, that mutation removed and the rest anchor added) — one run; the
effect of the change is not separable from noise. Peak **75–76 MB**. Launch → first paragraph row
**1.43–1.86 s** (book 0.21–0.26 s). Screenshots [once]: justified + hyphenated, 12-sentence 0:3 whole.

## Pure SwiftUI (`-swiftui`: ScrollView + LazyVStack + ScrollPosition, TextKit rows) — ~2 h, failed
- iPad: 4/8 (3, 6, 7, 8 pass; 1, 2, 4, 5 land on 25:61–63 or drift 20 pt). iPhone stacked: tests 1–2
  hit "Timed out while evaluating UI query" (main thread saturated); run aborted. Not rerun since.
- Caveat: my hold ports the UIKit loop (`scrollTo(y:)` from every row's `onGeometryChange`), a feedback
  loop and the likely source of ~13,000 corrections in 10 s; `scrollTargetLayout` (the native top-id
  pin) was switched off because it fought it; the iPhone hang may be my two-pane follow loop. No
  SwiftUI-native design was tried. `scrollTo(y:)` takes offset + `contentInsets.top` (32 pt);
  off-screen rows' `onGeometryChange` frames go stale.

## Rest anchor — what Phase 1 must design (hazards found by reading `Pane.swift`; none was run)
- No time limit: until the next drag it snaps back ANY non-drag scroll (status-bar scroll-to-top,
  VoiceOver/keyboard, app-made `setContentOffset`); each must clear or reset it. Keeping the top row's
  place moves everything below it down by the growth (as Android does [assumed]; opposite of UIKit's
  default).
- A finger resting on the list skips the correction, yet `lastPosition` records the shifted place; a
  following bar tap re-jumps there.
- A touch that stops a deceleration with no end callback leaves `rest` nil, so the drift returns
  [assumed, unverified].
- The shifted position is published before the correction: nothing may be saved from that callback.
- Follower pane not anchored; a top row growing mid-fling is uncorrected; a one-frame flash of the shift
  is not excluded by 1 s sampling. Only reasoned: a row growing below the top with the anchor active; a
  top reached by a fling (test 13 lands by a held drag); iPhone.

## Rest anchor — outcome (Plan 2B, the app's reader with translation)
- **No persistent rest anchor was built.** The app does not re-apply a remembered place on every layout
  pass; a row's height changes only through one call, `ReaderListController.rowsChanged`, which
  re-configures the rows (`reconfigureItems`) and keeps the row on top in the same turn. So the hazards
  above (a snap-back of system scrolls, a shift recorded under a resting finger, `rest` left nil by a
  caught fling) have no persistent state to act on.
- **Through the layout first — measured impossible.** Plan 2B first tried to keep a straddling row's
  top inside `ReaderListLayout` (the invalidation context's offset adjustment). With `reconfigureItems`
  UIKit itself moves the offset by the row's whole growth when less than half of the top row is visible
  (inside its own offset restore, after the layout's context returned 0): 20 / 60 / 300 pt growths moved
  the text by up to 55 pt; an adjustment from the layout made compositional layout drop every measured
  height (oscillation), and a cell's self-invalidation was sometimes processed late or never.
- **What the app does (ruling R1):** at rest, `rowsChanged` reads the top row's on-screen top,
  re-configures, lays out at once and puts that top back through `setOffset` (the one writer of the
  offset) before anything is drawn; a row that shrank below the part scrolled past keeps its last point
  at the top edge (R2). During a jump's hold, the hold's target is put back and the hold runs on. While
  a finger is on the list, it drags or it decelerates, nothing is re-configured and no offset is
  written: the rows wait for the scroll's end, a touch's end, a tap, a jump or a 250 ms retry. Cost: a
  translation for a paragraph already on screen appears only when the scroll stops.
- **The hold now ends on a scroll the app did not make** (VoiceOver, keyboard, pointer wheel), told
  apart from UIKit's own moves inside its layout pass by a flag set around `layoutSubviews`: the
  spike's rule 3 ("system scrolls do not end it") is reversed.
- **Tested:** unit tests at six measured visibilities of the top row (a 1 pt sliver to most of it,
  growing and shrinking, at rest and during a hold) on iPhone 17 and iPad Pro 11-inch (M5); the UI
  test `TranslationSmokeUITests.testTranslation` with the real en→de model: the paragraph on top keeps its
  top (±1 pt) while its translation arrives at open and while the screen fills at rest, and slow drags
  over rows whose translations are still arriving move the paragraph on top exactly with the finger
  (±10 pt of a yardstick drag). In the places the UI test reaches (a masthead or most of the top row
  on screen) UIKit keeps the top row by itself — with the correction disabled the test still passed —
  so the sliver case (less than half of the top row visible) is covered by the unit tests only. Real
  touches and VoiceOver scrolls are a device check (`ios/CLAUDE.md`, "Hand checks for the device
  pass").

## Open items for Phase 1 (untested unless marked)
- Estimated rows above the top and an estimated `contentSize` (scroll indicator, end clamp, scrolling a
  long way up after a far jump) — only the short drags of tests 10/12 are covered.
- Untested save triggers (scroll end, backgrounding); never run: stacked ↔ side-by-side switch; not
  built: stacked two-way scrolling. Test 7's weakness; device frame timing (simulator 60 Hz, 9–17 %).
- **TextKit 2** (`NSTextLayoutManager`) not evaluated: TextKit 1 was not compared with it, including
  on selection (the TextKit 1 view has none; word-selection handles would be hand-built).
- **Pictures never change height** in the spike (fixed solid rectangles laid out at once), so a picture
  decoding late, and the anchor's behaviour when it does, are untested.
- **Hyphenation tried for `en` only** (`kCTLanguageAttributeName = "en"` on every paragraph); the
  design wants the language per paragraph.
- Step 9 (user, device: scrolling and text feel) — not yet answered.
