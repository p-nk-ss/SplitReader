# Reader list spike — findings (Phase 0, 2026-11-28)

Synthetic book: 5,000 paragraphs / 40 chapters / 51 pictures (5,091 rows), seeded; translations arrive
0.2–8 s late at 0.6–1.8× length. Simulators (iOS 26.5): iPad Pro 11-inch (M5), iPhone 17.
## Decision
- **List: `UICollectionView`** (compositional layout, one full-width item, `.estimated(160)`); cells size
  themselves in `preferredLayoutAttributesFitting` with the TextKit objects that draw them.
  `contentInsetAdjustmentBehavior = .never` and the list sits inside the safe area: viewport top ==
  `contentOffset.y`, no inset arithmetic.
- **Text: TextKit 1** (`NSLayoutManager` in a custom `UIView`): justified, `hyphenationFactor = 1`, 24 pt
  indent, 1.4 line height, `kCTLanguageAttributeName = "en"`. One object measures, draws and hit-tests
  (word tap = `glyphIndex(for:)` + `lineFragmentUsedRect`), so measured height == drawn height.
- All eight UI tests pass on both simulators; pure SwiftUI does not (below). The spec's call stands.

## The hold (Pane.swift)
1. `jump(p)`: target = row(p).minY + p.offset, clamped to `[0, contentSize − height]`; up to 6
   synchronous `layoutIfNeeded` + set-offset passes (the first often runs before contentSize exists).
2. A `UICollectionView` subclass reports every `layoutSubviews`; for ≤ 10 s each pass re-applies the
   target when `contentOffset` is off by > 0.25 pt.
3. It ends on `scrollViewWillBeginDragging` or the deadline — **not** on "offset moved by someone else"
   (Android's rule): UIKit itself moves `contentOffset` while cells self-size (28 pt here); with that rule
   test 2 failed. So every programmatic scroll the app makes must end the hold explicitly.
4. Any change of the list's **size** (rotation, bars taking/giving height) re-jumps to the position held
   just before it; position reports are ignored until the new size is laid out.
5. Stacked: the translation pane follows the top pane (permanent hold); not user-scrollable yet.
## iOS vs the Android assumptions
- **Bars:** UICollectionView does not keep the first visible row when its height changes: showing the
  bars after the hold ended moved `25:60:37` to `25:59:197` (one estimated height, 160 pt), every run.
  Rule 4 fixes it; LazyColumn gives this for free.
- **Estimates help jumps:** rows above the target stay estimated, so with `-instant` a far jump is exact in
  one pass; late translations still drift the top 28 pt without the hold.
- **Rotation** kept `25:60` even without rule 4 (also after four drags). **End:** `-jump 39:124:0`
  clamps to `39:121:≈139` and stays.

## Seen-failing (iPad; every break reverted)
1 jump ignores offset → `25:60:0`. 2 hold loop removed → `25:60:65`; the brief's paragraph-only check
PASSED, so test 2 now also checks offset ±1. 3 drag keeps the hold → snap back; 20 pt/0.5 s nudge → "kept
moving". 4 no save → `0:0:-120`. 5 no code break fails it → expectation `25:61` seen failing. 6 tap shifts
400 pt → `25:61` (only once the test waits for the hold to end — the hold masked it); no toggle → "did
not show". 7 hold removal does not fail it → expectation "38" seen failing. 8 `word(at:)` nil → "no word";
word tap also toggling → "toggled the bars".

## Measurements (Release, iPad simulator on the Mac GPU — indicative only)
- 60 XCUITest swipes reached only paragraph ~111, so `-autofling` scrolls 0 → 500 at 5,000 pt/s with late
  translations: 2,077 frames, **322 dropped (13.4 %)** against 120 Hz. Peak footprint **75 MB**.
  Launch → first paragraph row **1.76 s** (book generation 0.26 s of it). Screenshots: justified,
  hyphenated (re-/sponsibility); 12-sentence paragraph 0:3 whole; halves share one row height.

## Pure SwiftUI (`-swiftui`: ScrollView + LazyVStack + ScrollPosition, TextKit rows), ~2 h
- iPad **4/8** (3, 6, 7, 8 pass; 1, 2, 4, 5 land on 25:61–63 or drift 20 pt). iPhone stacked: tests 1–2
  hit XCUITest "Timed out while evaluating UI query" (main thread saturated); run aborted.
- Causes: `scrollTo(y:)` is in offset + `contentInsets.top` (32 pt) space; `onGeometryChange` frames of
  rows kept off screen go stale; the hold fights LazyVStack re-estimation (~13,000 corrections in 10 s);
  `scrollTargetLayout` re-pins the top id and undoes `scrollTo(y:)`.

## Open items for Phase 1
- Step 9 (user, device): scrolling/text feel — not yet answered.
- Device frame timing (13 % drops on the simulator; text layout runs on the main thread — cache heights).
- Stacked: scrollable translation pane with two-way sync, no feedback loop. Masthead/picture at the top
  reports "next paragraph, negative offset" (e.g. `0:0:-120`) — decide if that is the stored form.
