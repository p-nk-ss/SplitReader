import MirrolitCore
import SwiftUI

/// The reader list in SwiftUI: one `ReaderListController`, created once. Content and appearance
/// reach it only when they really changed (`updateUIViewController` runs on every update of the
/// screen). A new `pendingJump` is passed to the controller's `jump` once, then `onJumpConsumed`
/// is called; the hold belongs to the controller and outlives the update that clears the jump.
/// `startsAtTop` places the list at the book's start instead of a jump. The controller is attached to
/// `flush` for as long as it lives: the owner's `flush.flush()` makes it report the place on top within
/// the call (`flushPosition`). `translation` and
/// `sourceLanguage` reach the controller when they changed (`update(translation:)`,
/// `update(sourceLanguage:)`). While the translation is shown the divider's grip lies over the
/// columns: prominent while `barsVisible`; a drag's release (or a VoiceOver step) hands
/// `onSplitRatio` the new ratio once, for the reader to store through `LiveAppearance`. `selection`
/// reaches the controller when it changed (`setSelection`) — the owner hands back its selection
/// after every drag report, since the next clamp reads the other end from it; a long press on a word
/// calls `onWordPressed` unless `wordHighlightEnabled` is false; a handle's moves call
/// `onSelectionDrag` and its release (or cancel) `onSelectionDragEnd`. `chromeFrames` are the frames
/// (window coordinates) of the reader's chrome over the list: a touch there never reaches the list.
/// `clock` is the list's time source, read once when the controller is made (nil: the system's
/// clock; tests pass a manual one).
struct ReaderList: UIViewControllerRepresentable {
    let content: ReaderContent
    let appearance: ReadingAppearance
    var translation: TranslationSnapshot = .off
    var sourceLanguage: String?
    let pendingJump: ReaderJump?
    let startsAtTop: Bool
    let flush: ReaderListFlush
    var onJumpConsumed: () -> Void
    var onPositionChanged: (ReadingPosition) -> Void
    var onBookEndChanged: (Bool) -> Void
    var onVisibleRange: (ReadingPosition, ReadingPosition) -> Void = { _, _ in }
    var onDownload: (Language) -> Void = { _ in }
    var barsVisible = true
    var onSplitRatio: (Float) -> Void = { _ in }
    let selection: ListSelection?
    let wordHighlightEnabled: Bool
    let onWordPressed: (_ chapter: Int, _ paragraph: Int, _ utf16Offset: Int) -> Void
    let onSelectionDrag: (_ start: Int, _ end: Int) -> Void
    let onSelectionDragEnd: () -> Void
    let chromeFrames: [CGRect]
    var onTap: () -> Void
    var clock: (any ReaderListClock)?

    final class Coordinator {
        var content: ReaderContent?
        var appearance: ReadingAppearance?
        /// The jump last passed to the controller; nil once the owner cleared it.
        var handledJump: ReaderJump?
        /// The handle the controller is attached to.
        var flush: ReaderListFlush?
        var startedAtTop = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> ReaderListController {
        let controller = ReaderListController(
            content: content, appearance: appearance, translation: translation, sourceLanguage: sourceLanguage,
            clock: clock ?? SystemReaderListClock())
        context.coordinator.content = content
        context.coordinator.appearance = appearance
        return controller
    }

    func updateUIViewController(_ controller: ReaderListController, context: Context) {
        let seen = context.coordinator
        controller.onTap = onTap
        controller.onPositionChanged = onPositionChanged
        controller.onBookEndChanged = onBookEndChanged
        controller.onVisibleRange = onVisibleRange
        controller.onDownload = onDownload
        controller.onSplitRatio = onSplitRatio
        controller.barsVisible = barsVisible
        controller.wordHighlightEnabled = wordHighlightEnabled
        controller.onWordPressed = onWordPressed
        controller.onSelectionDrag = onSelectionDrag
        controller.onSelectionDragEnd = onSelectionDragEnd
        controller.chromeFrames = chromeFrames
        // Once per handle: an update of a list that is being replaced never takes the handle back from
        // the new one.
        if seen.flush !== flush {
            seen.flush?.detach(controller)
            seen.flush = flush
            flush.attach(controller)
        }
        if let old = seen.content, let oldAppearance = seen.appearance,
           !Self.sameContent(old, content) || oldAppearance != appearance {
            if old.book.filePath != content.book.filePath {
                // Another book: its place is decided again (`startsAtTop` or its own jump).
                seen.startedAtTop = false
                seen.handledJump = nil
            }
            controller.update(content: content, appearance: appearance)
        }
        seen.content = content
        seen.appearance = appearance
        // The controller compares these itself (unchanged: nothing happens); both at once make one
        // re-layout when both change it.
        controller.update(translation: translation, sourceLanguage: sourceLanguage)
        // After the content: the selection names a paragraph of the rows shown now.
        if controller.selection != selection { controller.setSelection(selection) }

        if let jump = pendingJump {
            if jump != seen.handledJump {
                seen.handledJump = jump
                controller.jump(jump)
                let consumed = onJumpConsumed
                Task { @MainActor in consumed() }  // never a state change during this view update
            }
        } else {
            seen.handledJump = nil
            if startsAtTop, !seen.startedAtTop {
                seen.startedAtTop = true
                controller.startAtTop()
            }
        }
    }

    /// The list is leaving the screen: it reports its place itself (SwiftUI may dismantle it before
    /// the owner hears that the screen has gone, or replace it with the owner hearing nothing), then
    /// lets go of the handle.
    static func dismantleUIViewController(_ controller: ReaderListController, coordinator: Coordinator) {
        if controller.isViewLoaded { controller.flushPosition() }
        coordinator.flush?.detach(controller)
    }

    /// The same book with the same rows (a picture shown or hidden makes new rows).
    private static func sameContent(_ a: ReaderContent, _ b: ReaderContent) -> Bool {
        a.book.filePath == b.book.filePath && a.index.rows == b.index.rows
    }
}
