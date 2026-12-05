import MirrolitCore
import UIKit

/// A chapter's masthead (Android `ChapterMasthead`, ReaderChrome.kt:184-226): "— N —" in JetBrains
/// Mono, the title in Newsreader italic when it has one, and a short rule, centred between the
/// page margins. The reader's text-size setting does not scale it; Dynamic Type does (ChromeFonts).
/// One accessibility header element, "Chapter N, <title>".
final class MastheadCell: ReaderRowCell {
    static let reuseIdentifier = "masthead"

    /// Android's 56 pt for the first chapter, so the translation banner floating over the top of the
    /// list never covers "— 1 —" (notes §2 rule 10); more when the banner's pill reaches lower (a
    /// large text size, a label wrapping on a narrow screen): then `gapBelowBanner` under it.
    static let firstChapterTop: CGFloat = 56
    static let gapBelowBanner: CGFloat = 8
    static let chapterTop: CGFloat = 36
    static let bottom: CGFloat = 8
    static let titleGap: CGFloat = 4
    static let ruleGap: CGFloat = 10
    static let ruleSize = CGSize(width: 48, height: 1)

    let numberLabel = UILabel()
    let titleLabel = UILabel()
    let rule = UIView()
    private var chapter = 0
    private var title = ""
    private var margin: CGFloat = 0
    private var palette = ReaderPalette.of(.PAPER)

    override init(frame: CGRect) {
        super.init(frame: frame)
        numberLabel.textAlignment = .center
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        for view in [numberLabel, titleLabel, rule] as [UIView] {
            view.isAccessibilityElement = false
            contentView.addSubview(view)
        }
        isAccessibilityElement = true
        accessibilityTraits = .header
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: MastheadCell, _) in
            cell.applyText()
        }
    }

    func configure(chapter: Int, title: String, margin: CGFloat, palette: ReaderPalette) {
        self.chapter = chapter
        self.title = Self.isBlank(title) ? "" : title
        self.margin = margin
        self.palette = palette
        rule.backgroundColor = palette.rule
        accessibilityIdentifier = "masthead_\(chapter)"
        accessibilityLabel = self.title.isEmpty ? "Chapter \(chapter + 1)" : "Chapter \(chapter + 1), \(self.title)"
        applyText()
    }

    private func applyText() {
        numberLabel.attributedText = NSAttributedString(string: "— \(chapter + 1) —", attributes: [
            .font: ChromeFonts.monoUIFont(11, weight: .regular, traits: traitCollection),
            .kern: 0.6,
            .foregroundColor: palette.ink4,
        ])
        titleLabel.isHidden = title.isEmpty
        titleLabel.font = ChromeFonts.serifUIFont(14, weight: .regular, italic: true, traits: traitCollection)
        titleLabel.textColor = palette.ink2
        titleLabel.text = title
        setNeedsLayout()
    }

    /// Kotlin `isNullOrBlank` for a title: empty or only white space.
    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.properties.isWhitespace)
    }

    private struct Frames {
        var number, title, rule: CGRect
        var height: CGFloat
    }

    private func frames(width: CGFloat) -> Frames {
        let inner = max(1, width - 2 * margin)
        var y = chapter == 0 ? Self.firstTop(width: width, traits: traitCollection) : Self.chapterTop
        let numberHeight = ceil(numberLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
        let number = CGRect(x: margin, y: y, width: inner, height: numberHeight)
        y = number.maxY
        var titleFrame = CGRect(x: margin, y: y, width: inner, height: 0)
        if !title.isEmpty {
            y += Self.titleGap
            let h = ceil(titleLabel.sizeThatFits(CGSize(width: inner, height: .greatestFiniteMagnitude)).height)
            titleFrame = CGRect(x: margin, y: y, width: inner, height: h)
            y = titleFrame.maxY
        }
        y += Self.ruleGap
        let rule = CGRect(
            x: (width - Self.ruleSize.width) / 2, y: y, width: Self.ruleSize.width, height: Self.ruleSize.height)
        return Frames(number: number, title: titleFrame, rule: rule, height: rule.maxY + Self.bottom)
    }

    /// The first masthead's top: 56 pt, or below the lowest progress pill with a gap.
    static func firstTop(width: CGFloat, traits: UITraitCollection) -> CGFloat {
        max(firstChapterTop, TranslationBannerMetrics.pillBottom(width: width, traits: traits) + gapBelowBanner)
    }

    override func measure(width: CGFloat) -> CGFloat {
        frames(width: width).height
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let f = frames(width: bounds.width)
        numberLabel.frame = f.number
        titleLabel.frame = f.title
        rule.frame = f.rule
    }
}
