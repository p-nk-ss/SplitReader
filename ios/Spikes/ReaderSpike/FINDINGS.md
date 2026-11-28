# Reader list spike — findings (Phase 0, 2026-11-28)

Synthetic book: 5,000 paragraphs / 40 chapters / 51 pictures, seeded; translations arrive 0.2–8 s after
a row appears (`-lateMin s` raises the floor). iPad Pro 11-inch (M5) = side by side, iPhone 17 = stacked
(iOS 26.5). Tags: **[test]** committed UI test, **[once]** one-off/hand check, **[sbs]**/**[stk]** layout.

## Decision
- **List: `UICollectionView`** (compositional layout, one full-width item, `.estimated(160)`); cells size
  themselves in `preferredLayoutAttributesFitting` with the TextKit objects that draw them.
  `contentInsetAdjustmentBehavior = .never`, list inside the safe area: viewport top == `contentOffset.y`.
- **Text: TextKit 1** (`NSLayoutManager` in a custom `UIView`): justified, `hyphenationFactor = 1`, 24 pt
  indent, 1.4 line height, `kCTLanguageAttributeName = "en"`; one object measures, draws, hit-tests.
- **TextKit 2 was not evaluated.** The brief's 8 UI tests + 3 added pass [test]; my SwiftUI attempt failed.

## The hold (Pane.swift)
1. `jump(p)`: target = row(p).minY + p.offset, clamped to `[0, contentSize − height]`; up to 6
   synchronous `layoutIfNeeded` + set-offset passes (the first often runs before contentSize exists).
2. A `UICollectionView` subclass reports every `layoutSubviews`; for ≤ 10 s each pass re-applies the
   target when `contentOffset` is off by > 0.25 pt.
3. It ends on `scrollViewWillBeginDragging` or the deadline, not on "offset moved by someone else"
   (Android's rule): with it test 2 failed — UIKit moved `contentOffset` itself during the jump [once];
   so system scrolls (status-bar tap, accessibility scroll) do NOT end it.
4. Any change of the list's **size** (rotation, bars) re-jumps to the position held just before it.
   Stacked: the translation pane follows the top pane with a permanent hold; not user-scrollable.
5. While a hold runs, every position it reports is also saved (`ReaderController.positionChanged`) —
   that, not the brief's scroll-end/background saves, is what test 4 (relaunch) exercises.

## What the tests show, exactly
- Late growth under a held position: tests 2/7 [sbs]. Stacked, the original pane's rows never change
  height: on iPhone tests 2, 4, 7 see no late growth in the pane they read.
- **Stacked follower** (test 11, `spike.position2`) [test][stk]: sampled for 12 s from launch while 8
  translations arrived, the translation pane's top stayed `25:60:37`, then still `25:60` after settling.
- **Reading without a hold** (test 9) [test][sbs]: hold over, two long slow drags, 5 late translations
  arrive in the next 12 s (`-lateMin 5`): top stayed `25:65:343` in every sample. Rows grow below the top;
  rows above it were already measured. No drift measured while reading, so no fix was tried.
- **Scrolling back into estimated rows** (test 10) [test][sbs]: after a far `-instant` jump, 4 slow
  347 pt drags down into rows still at the 160 pt estimate, then 4 back up as control. Text lagged the
  finger 12.4–15.9 pt down, 12.9–16.4 pt up (touch slop): no estimate jump; UIKit seems to compensate.
- **Bars** (test 6, both layouts): without rule 4, showing the bars after the hold ended moved `25:60:37`
  to `25:59:197`, one estimated height [sbs, twice]. Tests 5/6 wait for the hold to end first.
- Rotation without rule 4 still kept `25:60` [once]. Test 7 only checks "chapter 39 for 12 s", not the
  true end (observed clamp `39:121:≈139`) [once]. Hold-less far jump: exact with `-instant`, 28 pt off
  (`25:60:65`) with late translations [once].

## Seen-failing (each break reverted)
1 offset ignored → `25:60:0`. 2 hold loop removed → `25:60:65` (paragraph-only check passed, so test 2
also checks offset ±1). 3 hold kept on drag → snap back; 20 pt/0.5 s nudge → "kept moving". 4 no save →
`0:0:-120`. 5, 7 no code break fails them → expectation breaks seen failing. 6 400 pt shift on tap →
`25:61`; no toggle. 8 `word(at:)` nil; word tap toggling bars. 9 +10 pt on every arrival → `25:66:16`
became `:26`; "no pending row" failed on its own with a short drag. 10 +40 pt at drag end → control
23.6 > 20 (into-assertion not reached). 11 follower one paragraph off → `25:61:37`. The "arrivals > 0"
guards of tests 9/11 were not seen failing on their own.

## Measurements (Release, iPad simulator, Mac GPU — indicative only)
- `-autofling` 0 → 500 at 5,000 pt/s with late translations. The display link ran at **60 Hz**
  (interval 1/60 s, not 120): 2 runs, **13.4 %** (322 of 2,399) and **16.9 %** (406 of 2,397) frames
  dropped. Peak footprint **75–76 MB**. Launch → first paragraph row **1.76–1.86 s** (book 0.26 s).
  Screenshots [once, by eye]: justified + hyphenated; 12-sentence 0:3 whole; halves share a row height.

## Pure SwiftUI (`-swiftui`: ScrollView + LazyVStack + ScrollPosition, TextKit rows) — ~2 h, failed
- iPad: 4/8 (3, 6, 7, 8 pass; 1, 2, 4, 5 land on 25:61–63 or drift 20 pt). iPhone stacked: tests 1–2
  hit "Timed out while evaluating UI query" (main thread saturated); run aborted.
- Caveat: my hold is a port of the UIKit loop — `scrollTo(y:)` driven from every row's
  `onGeometryChange` — itself a feedback loop and the likely source of the ~13,000 corrections in 10 s.
  The native mechanism (`scrollTargetLayout` re-pinning the top id) was switched off because it fought
  that loop. The iPhone hang may partly be my two-pane follow loop, not SwiftUI. A SwiftUI-native design
  was not tried. Found: `scrollTo(y:)` takes offset + `contentInsets.top` (32 pt); off-screen rows'
  `onGeometryChange` frames go stale.

## Open items for Phase 1 (untested unless marked)
- Drift without a hold: measured none in one scenario (test 9); not tested with rows above the top
  still estimated, on iPhone, or with pictures/images decoding late.
- Estimated rows above the top and an estimated `contentSize` (scroll indicator, end clamp, scrolling a
  long way up after a far jump) — only the short case of test 10 is covered.
- System-initiated scrolls vs the hold (status-bar scroll-to-top, VoiceOver/accessibility scroll,
  keyboard): the hold fights them for up to 10 s; every app-made scroll must also end it.
- Untested save triggers: scroll end, backgrounding (test 4 relies on the hold save). Never run: the stacked ↔ side-by-side switch (size-class change carrying the position). Not built:
  stacked translation pane scrolling with two-way sync. Test 7's weakness (above).
- Device frame timing (simulator 60 Hz, 13–17 % drops at 5,000 pt/s; text layout on the main thread).
- Step 9 (user, device): scrolling and text feel — not yet answered.
