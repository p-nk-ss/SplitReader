import MirrolitCore
import UIKit

/// What a paragraph row's translation column draws (plan 2B "Differs from Android" 1: side by side on
/// every width), decided by the list when it configures the cell: the cell draws and measures only
/// this, never the list's live data, so a row changes only when it is configured again.
struct TranslationDrawing {
    enum Content {
        /// The translation is awaited.
        case placeholder(TranslationPlaceholderView.Metrics)
        /// The text under the note line, when there is one.
        case text(NSAttributedString, note: ParagraphNoteView.Drawing?)
    }

    /// The share of the row's width the original column takes.
    var ratio: CGFloat
    /// A right-to-left book: the original column is on the right.
    var originalOnRight: Bool
    var content: Content
    /// The language of the column's text, for VoiceOver (nil: none known).
    var language: String?
    var palette: ReaderPalette
    /// No shimmer and no cross-fade.
    var reduceMotion: Bool
    /// Points per device pixel of the screen the list is on: the columns and the rule sit on whole
    /// pixels (text placed between pixels is resampled and looks soft).
    var scale: CGFloat = 1
}

/// One paragraph (Android `ParagraphItem`, ReaderPane.kt:380-493). Without a translation drawing: the
/// text between the page margins, then the paragraph spacing under it (1C's one column). With one:
/// two columns side by side — the original in `width × ratio` (the page margin outside, 12 pt before
/// the rule), a 1 pt `rule` line, the translation column (12 pt after the rule, the page margin
/// outside) — tops aligned, the row as tall as the taller column, then the paragraph spacing.
final class ParagraphCell: ReaderRowCell {
    static let reuseIdentifier = "paragraph"
    /// Between a column's text and the rule (Android `padding(end = 12.dp)` / `padding(start = 12.dp)`).
    static let columnGap: CGFloat = 12
    /// The cross-fade from the placeholder to the text (Android `Crossfade`, `MotionTokens.Medium`).
    static let resolveSeconds: CFTimeInterval = 0.25
    /// Core Animation keeps a transition under its own key, whatever key it was added with.
    static let resolveAnimationKey = kCATransition

    let textBlock = TextBlockView()
    /// The translation column: its views fade together.
    let translationColumn = UIView()
    let translationBlock = TextBlockView()
    let placeholder = TranslationPlaceholderView()
    let noteView = ParagraphNoteView()
    let rule = UIView()
    /// The selection's two ends, above everything else in the cell.
    let handles = SelectionHandlesView()
    /// "Download and translate" was tapped for this language.
    var onDownload: ((Language) -> Void)?

    private var margin: CGFloat = 0
    private var spacing: CGFloat = 0
    private(set) var translation: TranslationDrawing?
    private var variant = 0
    /// The paragraph last configured, and whether its column showed the placeholder.
    private var shown: (chapter: Int, paragraph: Int, placeholder: Bool)?
    /// The selected range of the original and the paragraph it belongs to: applied again after every
    /// configure of that paragraph, dropped when the cell shows another one or goes back to the pool.
    private var selection: (range: Range<Int>, palette: ReaderThemeKey, chapter: Int, paragraph: Int)?
    /// The cell's accessibility elements without the handles (nil: UIKit finds them).
    private var baseElements: [Any]?
    /// The z position the list's layout gives the cell.
    private var layoutZPosition: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(textBlock)
        contentView.addSubview(rule)
        contentView.addSubview(translationColumn)
        translationBlock.isColumn = true
        translationColumn.clipsToBounds = false
        for view in [translationBlock, placeholder, noteView] as [UIView] { translationColumn.addSubview(view) }
        noteView.onTap = { [weak self] language in self?.onDownload?(language) }
        contentView.addSubview(handles)
    }

    /// A cell taken from the pool shows its paragraph afresh: no cross-fade, even for the paragraph
    /// it showed before (the fade is for a shown cell whose translation arrives); no shimmer until shown.
    override func prepareForReuse() {
        super.prepareForReuse()
        shown = nil
        placeholder.setShimmerRunning(false)
        dropSelection()
        translationColumn.alpha = 1
    }

    func configure(
        text: NSAttributedString, margin: CGFloat, spacing: CGFloat, chapter: Int, paragraph: Int,
        translation: TranslationDrawing? = nil
    ) {
        self.margin = margin
        self.spacing = spacing
        // R11a: the 18 em threshold only in the columns of a two-column row.
        textBlock.isColumn = translation != nil
        textBlock.set(text)
        textBlock.accessibilityIdentifier = "original_\(chapter)_\(paragraph)"
        if let selection, selection.chapter == chapter, selection.paragraph == paragraph {
            textBlock.setHighlight(selection.range, palette: selection.palette)
        } else {
            dropSelection()
        }
        let wasPlaceholder = shown.map { $0.chapter == chapter && $0.paragraph == paragraph && $0.placeholder } ?? false
        self.translation = translation
        variant = Self.variant(of: translation)
        var isPlaceholder = false
        if let translation {
            translationColumn.isHidden = false
            rule.isHidden = false
            rule.backgroundColor = translation.palette.rule
            switch translation.content {
            case let .placeholder(metrics):
                isPlaceholder = true
                placeholder.isHidden = false
                placeholder.configure(metrics, palette: translation.palette, shimmer: !translation.reduceMotion)
                placeholder.accessibilityIdentifier = "translation_\(chapter)_\(paragraph)"
                noteView.isHidden = true
                translationBlock.isHidden = true
                translationBlock.set(NSAttributedString())
            case let .text(text, note):
                placeholder.isHidden = true
                placeholder.configure(nil, palette: translation.palette, shimmer: false)
                noteView.isHidden = note == nil
                if let note { noteView.configure(note) }
                translationBlock.isHidden = false
                translationBlock.set(text)
                translationBlock.accessibilityIdentifier = "translation_\(chapter)_\(paragraph)"
                translationBlock.accessibilityLanguage = translation.language
                if wasPlaceholder, !translation.reduceMotion {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = Self.resolveSeconds
                    fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)  // EaseStandard
                    translationColumn.layer.add(fade, forKey: Self.resolveAnimationKey)
                }
            }
            var elements: [Any] = [textBlock]
            if !noteView.isHidden { elements += noteView.elements }
            if !placeholder.isHidden { elements.append(placeholder) }
            if !translationBlock.isHidden, !translationBlock.attributedText.string.isEmpty { elements.append(translationBlock) }
            baseElements = elements
        } else {
            translationColumn.isHidden = true
            rule.isHidden = true
            placeholder.configure(nil, palette: ReaderPalette.of(.PAPER), shimmer: false)
            translationBlock.set(NSAttributedString())
            baseElements = nil
        }
        updateAccessibilityElements()
        shown = (chapter, paragraph, isPlaceholder)
        setNeedsLayout()
    }

    override var heightVariant: Int { variant }

    /// Distinguishes the drawings whose heights may differ at one width and one style.
    private static func variant(of drawing: TranslationDrawing?) -> Int {
        guard let drawing else { return 0 }
        var hasher = Hasher()
        hasher.combine(drawing.ratio)
        hasher.combine(drawing.originalOnRight)
        hasher.combine(drawing.scale)
        switch drawing.content {
        case let .placeholder(metrics):
            hasher.combine(0)
            hasher.combine(metrics.barHeight)
            hasher.combine(metrics.gap)
        case let .text(text, note):
            hasher.combine(1)
            let string = text.string
            // The exact text, not its canonical form (String's own hash normalizes it).
            if string.utf8.withContiguousStorageIfAvailable({ hasher.combine(bytes: UnsafeRawBufferPointer($0)) }) == nil {
                for byte in string.utf8 { hasher.combine(byte) }
            }
            hasher.combine(note?.label)
            hasher.combine(note?.button?.title)
        }
        return hasher.finalize()
    }

    /// Where everything goes in a row `width` wide.
    struct Frames {
        var original: CGRect
        var column: CGRect
        var rule: CGRect
        var height: CGFloat
    }

    func frames(width: CGFloat) -> Frames {
        guard let translation else {
            let textWidth = max(1, width - 2 * margin)
            let height = textBlock.height(forWidth: textWidth)
            return Frames(
                original: CGRect(x: margin, y: 0, width: textWidth, height: height), column: .zero, rule: .zero,
                height: height + spacing)
        }
        let layout = Self.columns(
            width: width, ratio: translation.ratio, originalOnRight: translation.originalOnRight, margin: margin,
            scale: translation.scale)
        var original = layout.original, column = layout.column, rule = layout.rule
        original.size.height = textBlock.height(forWidth: original.width)
        column.size.height = columnHeight(width: column.width)
        let tallest = max(original.height, column.height)
        rule.size.height = tallest
        return Frames(original: original, column: column, rule: rule, height: tallest + spacing)
    }

    /// The narrowest a column gets (one pixel is not readable, but the layout never inverts).
    static let minimumColumn: CGFloat = 1

    /// The columns' boxes and the rule in a row `width` wide (heights 0), on whole device pixels:
    /// the split `width × ratio` (`width × (1 − ratio)` when the original is on the right) rounded to
    /// a pixel, the 1 pt rule starting on the pixel nearest half a point before it, each column
    /// `columnGap` from the rule and `margin` (rounded to a pixel) from its edge. The left column,
    /// gaps, rule, right column and margins add up to the row, unless a column is held at
    /// `minimumColumn`. Nothing has a minimum readable width: a column narrower than a word wraps
    /// letter by letter (a 320 pt Slide Over list at margin 48 and ratio 0.3 gives 36 pt).
    static func columns(
        width: CGFloat, ratio: CGFloat, originalOnRight: Bool, margin: CGFloat, scale: CGFloat
    ) -> (original: CGRect, column: CGRect, rule: CGRect) {
        let s = max(1, scale)
        func pixel(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        let split = pixel(width * (originalOnRight ? 1 - ratio : ratio))
        let rule = CGRect(x: pixel(split - 0.5), y: 0, width: 1, height: 0)
        let m = pixel(margin)
        let left = CGRect(x: m, y: 0, width: max(minimumColumn, rule.minX - columnGap - m), height: 0)
        let rightX = rule.maxX + columnGap
        let right = CGRect(x: rightX, y: 0, width: max(minimumColumn, width - m - rightX), height: 0)
        return (originalOnRight ? right : left, originalOnRight ? left : right, rule)
    }

    /// The translation column's height at `width`: the placeholder's, or the note line's and the text's.
    private func columnHeight(width: CGFloat) -> CGFloat {
        guard let translation else { return 0 }
        switch translation.content {
        case .placeholder:
            return placeholder.height
        case let .text(_, note):
            return (note == nil ? 0 : noteView.height(forWidth: width)) + translationBlock.height(forWidth: width)
        }
    }

    override func measure(width: CGFloat) -> CGFloat {
        frames(width: width).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let f = frames(width: bounds.width)
        textBlock.frame = TextBlockView.frame(forText: f.original)
        handles.frame = contentView.bounds
        placeHandles()
        updateAccessibilityElements()  // handles placed only now (a new cell) are listed now
        guard translation != nil else { return }
        rule.frame = f.rule
        translationColumn.frame = f.column
        let width = f.column.width
        placeholder.frame = CGRect(x: 0, y: 0, width: width, height: placeholder.height)
        let noteHeight = noteView.isHidden ? 0 : noteView.height(forWidth: width)
        noteView.frame = CGRect(x: 0, y: 0, width: width, height: noteHeight)
        let text = CGRect(x: 0, y: noteHeight, width: width, height: translationBlock.height(forWidth: width))
        translationBlock.frame = TextBlockView.frame(forText: text)
    }

    /// The bands of both columns' tall paragraphs follow the list (`TextBlockView.updateBands`).
    func updateBands() {
        textBlock.updateBands()
        if !translationBlock.isHidden { translationBlock.updateBands() }
    }

    // MARK: Selection (Plan 2D)

    /// The UTF-16 index of the original's character under `pointInCell` (the cell's coordinates); nil
    /// off the original text (its margins, its indent, the translation column, the note).
    func originalIndex(at pointInCell: CGPoint) -> Int? {
        textBlock.characterIndex(at: textBlock.convert(pointInCell, from: self))
    }

    /// Highlights `range` of the original and shows the handles at its two ends (nil: none). Colour
    /// and two views only — no height changes; kept across configures of the same paragraph.
    func setSelection(_ range: Range<Int>?, palette: ReaderThemeKey) {
        guard let range, let shown else {
            dropSelection()
            updateAccessibilityElements()
            return
        }
        // The same selection again (every configure re-applies it): nothing to edit or place.
        if let selection, selection.range == range, selection.palette == palette, selection.chapter == shown.chapter,
           selection.paragraph == shown.paragraph, textBlock.highlight == range {
            return
        }
        textBlock.setHighlight(range, palette: palette)
        guard textBlock.highlight != nil else {
            dropSelection()
            updateAccessibilityElements()
            return
        }
        selection = (range, palette, shown.chapter, shown.paragraph)
        updateZPosition()
        placeHandles()
        updateAccessibilityElements()
    }

    /// The handles' dot centres in the cell's coordinates (nil: no selection shown).
    func handleCentres() -> (start: CGPoint, end: CGPoint)? {
        guard let selection, let anchors = textBlock.edgeAnchors(for: selection.range) else { return nil }
        return (
            SelectionHandlesView.centre(forAnchor: textBlock.convert(anchors.start, to: self)),
            SelectionHandlesView.centre(forAnchor: textBlock.convert(anchors.end, to: self)))
    }

    /// Where each end of the shown selection is read from while its handle is dragged (the cell's
    /// coordinates): the end's edge at the middle of its line (nil: no selection shown).
    func selectionCarets() -> (start: CGPoint, end: CGPoint)? {
        guard let selection, let carets = textBlock.edgeCarets(for: selection.range) else { return nil }
        return (textBlock.convert(carets.start, to: self), textBlock.convert(carets.end, to: self))
    }

    /// The original's caret nearest `pointInCell` (the cell's coordinates), anywhere — off the text
    /// it is the nearest line's end (`TextBlockView.caretIndex(nearest:)`); nil only with no text.
    func originalCaret(nearest pointInCell: CGPoint) -> Int? {
        textBlock.caretIndex(nearest: textBlock.convert(pointInCell, from: self))
    }

    /// The translation column's opacity while a selection is shown (1 without one).
    func setTranslationAlpha(_ alpha: CGFloat) {
        translationColumn.alpha = alpha
    }

    private func dropSelection() {
        selection = nil
        textBlock.setHighlight(nil, palette: .PAPER)
        handles.hide()
        updateZPosition()
    }

    /// The handles may reach below the cell into the next row's, which UIKit composites above this one
    /// as often as not (measured, Task 3): while it shows a selection the cell is lifted above its
    /// neighbours. Compositing only — touches and layout are unaffected.
    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        layoutZPosition = CGFloat(layoutAttributes.zIndex)
        updateZPosition()
    }

    private func updateZPosition() {
        layer.zPosition = selection == nil ? layoutZPosition : layoutZPosition + 1
    }

    /// The handles at the selection's ends, as the original is laid out now.
    private func placeHandles() {
        guard let selection, let anchors = textBlock.edgeAnchors(for: selection.range) else {
            handles.hide()
            return
        }
        handles.show(
            start: textBlock.convert(anchors.start, to: handles), end: textBlock.convert(anchors.end, to: handles),
            color: ReaderPalette.of(selection.palette).accent)
    }

    /// The handles follow the other elements while they show (a one-column cell lets UIKit find them).
    private func updateAccessibilityElements() {
        guard let baseElements else {
            accessibilityElements = nil
            return
        }
        accessibilityElements = handles.isShowing ? baseElements + [handles.start, handles.end] : baseElements
    }

    /// The translation's text as drawn (tests).
    var translationText: String? {
        guard translation != nil, !translationBlock.isHidden else { return nil }
        return translationBlock.attributedText.string
    }
}

/// The three shimmering bars in a translation column while its translation is awaited (Android
/// `TranslationPlaceholder`, ReaderPane.kt:659-675): bars `textSize × 0.78` tall, radius 3, widths
/// 100 %, 100 %, 60 %, `max(textSize × lineHeight − textSize × 0.78, 4)` apart. Their fill is `bg3`
/// with a soft band toward `ink` sweeping across every 1.1 s (`Modifier.shimmer`), none with Reduce
/// Motion. One accessibility element: "Translating".
final class TranslationPlaceholderView: UIView {
    struct Metrics: Equatable {
        var barHeight: CGFloat
        var gap: CGFloat

        init(_ appearance: ReadingAppearance) {
            let size = CGFloat(appearance.textSize)
            barHeight = size * 0.78
            gap = max(size * CGFloat(appearance.lineHeight) - barHeight, 4)
        }
    }

    static let shimmerKey = "shimmer"
    static let shimmerSeconds: CFTimeInterval = 1.1
    static let widths: [CGFloat] = [1, 1, 0.6]

    private(set) var metrics: Metrics?
    let bars = (0..<3).map { _ in UIView() }
    private let bands = (0..<3).map { _ in CAGradientLayer() }
    /// Motion is allowed (Reduce Motion off).
    private var motionAllowed = false
    /// The cell is displayed (not ended, not back in the pool).
    private var running = true
    private var shimmers: Bool { metrics != nil && motionAllowed && running }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for (bar, band) in zip(bars, bands) {
            bar.layer.cornerRadius = 3
            bar.clipsToBounds = true
            band.startPoint = CGPoint(x: 0, y: 0)
            band.endPoint = CGPoint(x: 1, y: 1)
            bar.layer.addSublayer(band)
            addSubview(bar)
        }
        isAccessibilityElement = true
        accessibilityLabel = "Translating"
        accessibilityTraits = .staticText
        // Core Animation drops a layer's animations while the app is in the background: back in
        // front, the sweep starts again.
        for name in [UIApplication.willEnterForegroundNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cameToFront), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func cameToFront() {
        updateShimmer()
    }

    /// The bars for `metrics` (nil: none shown) in `palette`, shimmering (`shimmer`: motion allowed)
    /// or still.
    func configure(_ metrics: Metrics?, palette: ReaderPalette, shimmer: Bool) {
        self.metrics = metrics
        motionAllowed = shimmer
        let highlight = Self.blend(palette.bg3, palette.ink, 0.07)
        for (bar, band) in zip(bars, bands) {
            bar.backgroundColor = palette.bg3
            band.colors = [palette.bg3.cgColor, highlight.cgColor, palette.bg3.cgColor]
        }
        updateShimmer()
        setNeedsLayout()
    }

    /// Reduce Motion changed: the sweep stops or starts, nothing else changes.
    func setMotionAllowed(_ allowed: Bool) {
        motionAllowed = allowed
        updateShimmer()
    }

    /// The cell is displayed (true) or has ended display or gone back to the pool (false).
    func setShimmerRunning(_ on: Bool) {
        running = on
        updateShimmer()
    }

    /// The bars' total height.
    var height: CGFloat {
        guard let metrics else { return 0 }
        return 3 * metrics.barHeight + 2 * metrics.gap
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let metrics else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.frame = CGRect(
                x: 0, y: CGFloat(i) * (metrics.barHeight + metrics.gap), width: bounds.width * Self.widths[i],
                height: metrics.barHeight)
            bands[i].frame = bar.bounds
        }
        CATransaction.commit()
        updateShimmer()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateShimmer()  // a layer leaving the window loses its animations
    }

    private func updateShimmer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (bar, band) in zip(bars, bands) {
            band.isHidden = !shimmers
            guard shimmers, window != nil, bar.bounds.width > 0 else {
                band.removeAnimation(forKey: Self.shimmerKey)
                continue
            }
            let width = bar.bounds.width
            let sweep = CABasicAnimation(keyPath: "transform.translation.x")
            sweep.fromValue = -width
            sweep.toValue = width
            sweep.duration = Self.shimmerSeconds
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .linear)
            band.add(sweep, forKey: Self.shimmerKey)
        }
    }

    /// Whether the bars shimmer now (tests).
    var isShimmering: Bool {
        bands.contains { $0.animation(forKey: Self.shimmerKey) != nil }
    }

    private static func blend(_ a: UIColor, _ b: UIColor, _ t: CGFloat) -> UIColor {
        var (r1, g1, b1, a1, r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat) =
            (0, 0, 0, 0, 0, 0, 0, 0)
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t)
    }
}

/// The line above a translation that says what happened to a paragraph in another language than the
/// book's (Android `ParagraphNoteLine`, ParagraphNoteLine.kt:61-97): the label in JetBrains Mono 11,
/// letter spacing 0.5, `ink3`; for a missing pack, the button that downloads it, 6 pt under the
/// label, then 2 pt; 4 pt under all. The download only ever starts from this button.
final class ParagraphNoteView: UIView {
    struct Button: Equatable {
        var title: String
        /// "Download and translate": filled; a running or failed download: outlined.
        var filled: Bool
        /// A running download ignores taps.
        var running: Bool
        var language: Language
    }

    struct Drawing {
        var label: String
        var button: Button?
        var palette: ReaderPalette
        /// The chrome's Dynamic Type size.
        var traits: UITraitCollection
        /// The translation column's text runs right to left: the line is aligned to the right.
        var rightToLeft: Bool

        /// The note line for `note` in a translation to `target` (`noteLabel`, the button's text).
        init(
            note: ParagraphNote, target: Language?, download: LanguageDownload?, palette: ReaderPalette,
            traits: UITraitCollection, rightToLeft: Bool
        ) {
            label = Self.label(note, target: target)
            if case let .needsModel(language, _) = note {
                button = Button(
                    title: Self.buttonTitle(download), filled: download == nil,
                    running: { if case .running = download { true } else { false } }(), language: language)
            }
            self.palette = palette
            self.traits = traits
            self.rightToLeft = rightToLeft
        }

        /// Android `noteLabel`.
        static func label(_ note: ParagraphNote, target: Language?) -> String {
            switch note {
            case let .translatedFrom(language):
                "\(language.badge) · from \(languageName(language.code))"
            case let .original(code):
                if let target, code == target.code {
                    "\(target.badge) · original"
                } else {
                    "\(String(code.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)[0]).uppercased()) · \(languageName(code)), not translated"
                }
            case let .needsModel(language, _):
                "\(language.badge) · \(languageName(language.code)), not translated"
            }
        }

        /// The button's text for the download of the note's language.
        static func buttonTitle(_ download: LanguageDownload?) -> String {
            LanguageDownload.title(download)
        }
    }

    /// Android `languageName`: a language tag's English name ("fi" → "Finnish", "hi-latn" → "Hindi
    /// (Latin)"), capitalised, or the tag uppercased when it is not known. Core's `LanguageName`, the
    /// one the word bubble's reasons use.
    nonisolated static func languageName(_ code: String) -> String {
        LanguageName.english(code)
    }

    static let labelSize: CGFloat = 11
    static let buttonLabelSize: CGFloat = 10
    static let buttonGap: CGFloat = 6
    static let afterButton: CGFloat = 2
    static let bottom: CGFloat = 4

    let label = UILabel()
    let button = UIButton(configuration: .plain())
    private(set) var drawing: Drawing?
    var onTap: ((Language) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 0
        label.accessibilityIdentifier = "paragraph_note"
        addSubview(label)
        addSubview(button)
        button.addAction(UIAction { [weak self] _ in self?.tapped() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ drawing: Drawing) {
        self.drawing = drawing
        let palette = drawing.palette
        label.attributedText = NSAttributedString(string: drawing.label, attributes: [
            .font: ChromeFonts.monoUIFont(Self.labelSize, weight: .regular, traits: drawing.traits),
            .kern: 0.5,
            .foregroundColor: palette.ink3,
        ])
        label.textAlignment = drawing.rightToLeft ? .right : .left
        button.isHidden = drawing.button == nil
        if let state = drawing.button {
            var c = UIButton.Configuration.plain()
            c.attributedTitle = AttributedString(state.title.uppercased(), attributes: AttributeContainer([
                .font: ChromeFonts.monoUIFont(Self.buttonLabelSize, weight: .semibold, traits: drawing.traits),
                .kern: 1.2,
                .foregroundColor: state.filled ? palette.bg : palette.ink,
            ]))
            c.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 16)
            c.image = Self.diamond(palette.accent)
            c.imagePadding = 10
            c.background.backgroundColor = state.filled ? palette.ink : palette.bg2
            c.background.strokeColor = palette.ink
            c.background.strokeWidth = 1
            c.background.cornerRadius = 4
            c.titleLineBreakMode = .byTruncatingTail
            button.configuration = c
            button.accessibilityLabel = state.title
            button.accessibilityTraits = state.running ? [.button, .notEnabled] : .button
        }
        setNeedsLayout()
    }

    /// The label, then the button when there is one (the cell's accessibility order).
    var elements: [Any] {
        button.isHidden ? [label] : [label, button]
    }

    private func tapped() {
        guard let state = drawing?.button, !state.running else { return }
        onTap?(state.language)
    }

    private struct Frames {
        var label, button: CGRect
        var height: CGFloat
    }

    private func frames(width: CGFloat) -> Frames {
        let labelSize = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let labelFrame = CGRect(x: 0, y: 0, width: width, height: ceil(labelSize.height))
        var y = labelFrame.maxY
        var buttonFrame = CGRect.zero
        if drawing?.button != nil {
            let fit = button.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let w = min(width, ceil(fit.width))
            let x = drawing?.rightToLeft == true ? width - w : 0
            buttonFrame = CGRect(x: x, y: y + Self.buttonGap, width: w, height: ceil(fit.height))
            y = buttonFrame.maxY + Self.buttonGap + Self.afterButton
        }
        return Frames(label: labelFrame, button: buttonFrame, height: y + Self.bottom)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        frames(width: width).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let f = frames(width: bounds.width)
        label.frame = f.label
        button.frame = f.button
    }

    /// The 6 pt square turned 45° in the accent colour, before the button's text.
    private static func diamond(_ color: UIColor) -> UIImage {
        let side: CGFloat = 6
        let box = ceil(side * 2.squareRoot())
        return UIGraphicsImageRenderer(size: CGSize(width: box, height: box)).image { context in
            let cg = context.cgContext
            cg.translateBy(x: box / 2, y: box / 2)
            cg.rotate(by: .pi / 4)
            color.setFill()
            cg.fill(CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
        }.withRenderingMode(.alwaysOriginal)
    }
}
