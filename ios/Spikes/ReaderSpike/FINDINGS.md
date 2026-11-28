# Reader list spike — findings (Phase 0, 2026-11-28)

Synthetic book: 5,000 paragraphs / 40 chapters / 51 pictures, seeded; translations arrive 0.2–8 s after a
row appears (`-lateMin s` raises the floor; `-lateFor c:p:s` fixes one paragraph's delay, even with
`-instant`). Seeded translation/original ratios reach ~2.65× (25:60: 52 → 138 chars), beyond the brief's
0.6–1.8×: `Book.swift` appends whole sentences past the target. iPad Pro 11-inch (M5) = side by side,
iPhone 17 = stacked (iOS 26.5). Tags: **[test]** UI test, **[once]** one-off/hand check, **[sbs]/[stk]**.

## Decision
- **List: `UICollectionView`** (compositional layout, one full-width item, `.estimated(160)`); cells size
  themselves in `preferredLayoutAttributesFitting` with the TextKit objects that draw them.
  `contentInsetAdjustmentBehavior = .never`, list inside the safe area: viewport top == `contentOffset.y`.
- **Text: TextKit 1** (`NSLayoutManager` in a custom `UIView`): justified, `hyphenationFactor = 1`, 24 pt
  indent, 1.4 line height, `kCTLanguageAttributeName = "en"`; one object measures, draws, hit-tests.
- **TextKit 2 was not evaluated.** The brief's 8 UI tests + 4 added pass [test]; my SwiftUI attempt failed.

## Holding the place (Pane.swift)
1. `jump(p)`: target = row(p).minY + p.offset, clamped to `[0, contentSize − height]`; up to 6
   synchronous `layoutIfNeeded` + set-offset passes (the first often runs before contentSize exists).
2. A `UICollectionView` subclass reports every `layoutSubviews`; for ≤ 10 s each pass re-applies the
   target when `contentOffset` is off by > 0.25 pt.
3. The hold ends on `scrollViewWillBeginDragging` or the deadline, not on "offset moved by someone else"
   (Android's rule): UIKit moves `contentOffset` itself (rule 5), so with it test 2 failed [once]; hence
   system scrolls (status-bar tap, accessibility scroll) do NOT end it.
4. Any change of the list's **size** (rotation, bars) re-jumps to the position held just before it.
   Stacked: the translation pane follows the top pane with a permanent hold; not user-scrollable.
5. **Rest anchor (new):** when the hold expires or a user scroll ends, the position becomes the rest
   anchor; every layout pass while not tracking/dragging/decelerating re-applies it; the next drag (or
   a jump) clears it. Needed because a row **straddling the top** that grows makes UIKit shift
   `contentOffset` by the growth: `25:60:37` → `25:60:65` (+28 pt) at rest, no hold [test 9 without it].
6. A running hold saves each position (`ReaderController.positionChanged`); test 4 relies on that save.

## What the tests show, exactly
- Late growth under a held position: tests 2/7 [sbs]. Stacked, the original pane's rows never change
  height: on iPhone tests 2, 4, 7 see no late growth in the pane they read.
- **At rest, top row grows** (test 9) [test][sbs]: `-instant -lateFor 25:60:14 -jump 25:60:37`; hold
  over at 10 s; the test proves 25:60 went "pending" → "arrived" inside its 8 s window. Without rule 5:
  `25:60:65` from sample 4 on. With it: `25:60:37` in all 8 (one 28 pt correction).
- **Stacked follower** (test 11) [test][stk]: `-instant -lateFor 25:60:4`; 25:60's translation row grows
  inside the 12 s window (pending at 1 s, arrived at 12 s); translation pane = `25:60:37` and its offset
  equals the original's (±1) in all 12 samples.
- **Estimated rows above the top** (test 10) [test][sbs]: after a far `-instant` jump, 4 slow 347 pt drags
  down into rows still at the 160 pt estimate: text lagged the finger 12.4–15.9 pt (signed −); 4 drags
  back up: +12.9–16.4 pt (touch slop). No estimate jump; UIKit compensates for rows above the top.
- **Row grown off screen** (test 12) [test][sbs]: 25:60 laid out with its placeholder, dragged ~1,600 pt
  off the top; its translation lands off screen (stale cached height); 7 drags back down until 25:60 is
  on screen: each −15.9 pt (slop only), no jump; at rest after the arrival no move (2 samples).
- **Bars** (test 6, both layouts): without rule 4, showing the bars after the hold ended moved `25:60:37`
  to `25:59:197`, one estimated height [sbs, twice]. Tests 5/6 wait for the hold to end first.
- Rotation without rule 4 kept `25:60` [once]. Test 7 checks only "chapter 39 for 12 s", not the true
  end (clamp `39:121:≈139`) [once]. A hold-less far jump is exact with `-instant` [once].

## Seen-failing (each break reverted)
1 offset ignored → `25:60:0`. 2 hold loop removed → `25:60:65` (paragraph-only check passed, so test 2
also checks offset ±1). 3 hold kept on drag → snap back; nudge timer → "kept moving". 4 no save →
`0:0:-120`. 5, 7 only expectation breaks fail them. 6 400 pt shift on tap → `25:61`; no toggle. 8
`word(at:)` nil; word tap toggling bars. 9 no rest anchor → `25:60:65`; delay 4 s → "arrived before";
30 s → "did not arrive". 10 push −40 pt only on downward drags → into errors +24…+27.6 while back stayed
+16.4. 11 follower offset −10 → `25:60:27|25:60:37`; delay 0.01 s / 30 s → the two guards. 12 the same
downward push → +24; delay 1 s → "arrived before it left". Not seen failing: test 12's "saw 25:60" and
at-rest assertions.

## Measurements (Release, iPad simulator, Mac GPU — indicative only)
`-autofling` 0 → 500 at 5,000 pt/s with late translations; the display link ran at **60 Hz**
  (interval 1/60 s). Dropped frames over 3 runs: **13.4 %, 16.9 %, 9.1 %**. The first two ran while
  each arrival also mutated the `@Observable` debug text (a hidden SwiftUI element re-rendered); the 9.1 %
  run had that removed and the rest anchor added — run-to-run noise is as large as that change.
  Peak footprint **75–76 MB**. Launch → first paragraph row **1.43–1.86 s** (book 0.21–0.26 s).
  Screenshots [once, by eye]: justified + hyphenated; 12-sentence 0:3 whole; halves share a row height.

## Pure SwiftUI (`-swiftui`: ScrollView + LazyVStack + ScrollPosition, TextKit rows) — ~2 h, failed
- iPad: 4/8 (3, 6, 7, 8 pass; 1, 2, 4, 5 land on 25:61–63 or drift 20 pt). iPhone stacked: tests 1–2
  hit "Timed out while evaluating UI query" (main thread saturated); run aborted. Not rerun since.
- Caveat: my hold ports the UIKit loop (`scrollTo(y:)` from every row's `onGeometryChange`), itself a
  feedback loop and the likely source of ~13,000 corrections in 10 s; the native mechanism
  (`scrollTargetLayout` re-pinning the top id) was switched off because it fought that loop; the iPhone
  hang may partly be my two-pane follow loop. A SwiftUI-native design was not tried. Found: `scrollTo(y:)`
  takes offset + `contentInsets.top` (32 pt); off-screen rows' `onGeometryChange` frames go stale.

## Open items for Phase 1 (untested unless marked)
- The rest anchor (rule 5) is tested only for one straddling row on iPad at rest; not during a fling's
  deceleration, on iPhone, for pictures decoding late, or together with VoiceOver.
- Estimated rows above the top and an estimated `contentSize` (scroll indicator, end clamp, scrolling a
  long way up after a far jump) — only the short drags of tests 10/12 are covered.
- System-initiated scrolls (status-bar scroll-to-top, accessibility scroll, keyboard): the hold fights
  them for ≤ 10 s and the rest anchor would pull them back; both must end on such scrolls.
- Untested save triggers: scroll end, backgrounding (test 4 relies on the hold save). Never run: the
  stacked ↔ side-by-side switch. Not built: stacked translation pane scrolling with two-way sync.
- Test 7's weakness; device frame timing (simulator 60 Hz, 9–17 % drops, main-thread text layout); Step 9
  (user, device: scrolling and text feel) — not yet answered.
