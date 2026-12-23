import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// `TransientNoticeView` with the longest notices (the no-voice text of every language of the app) on
/// the narrowest phone, at the default and the largest text size: it wraps inside the screen's
/// margins and is never cut (the user's answer of 2026-12-23, 4C Q4).
@MainActor
struct TransientNoticeViewTests {
    private static let width: CGFloat = 320
    /// `TransientNoticeView`'s outer margin and its text's inner padding.
    private static let margin: CGFloat = 16, horizontal: CGFloat = 16, vertical: CGFloat = 8

    @Test("every no-voice notice fits 320 pt at the default and the largest text size: wrapped, never cut")
    func noVoiceNoticesFit() {
        let texts = Language.allCases.map { WordSpeaker.noVoiceText(for: $0.code) } + [WordSpeaker.noVoiceText(for: nil)]
        for size in [DynamicTypeSize.large, .accessibility5] {
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
            let font = ChromeFonts.serifUIFont(14, weight: .regular, italic: false, traits: traits)
            for text in texts {
                let measured = Hosted.size(
                    TransientNoticeView(text: text, palette: ReaderPalette.of(.PAPER)), width: Self.width, dynamicType: size)
                let place = "\"\(text)\" at \(size)"
                #expect(measured.width <= Self.width, "\(place): \(measured)")
                // Every line the text needs inside the margins and the padding (SwiftUI's own breaking of
                // the same text at that width): wrapped there, not cut.
                let inner = Self.width - 2 * (Self.margin + Self.horizontal)
                let lines = Hosted.size(
                    Text(text).font(ChromeFonts.serif(14, dynamicType: size)).fixedSize(horizontal: false, vertical: true),
                    width: inner, dynamicType: size).height
                #expect(measured.height >= lines + 2 * Self.vertical - 1, "\(place): \(measured), text \(lines)")
                if size == .accessibility5, text != WordSpeaker.noVoiceText(for: nil) {
                    #expect(lines > 3 * font.lineHeight, "precondition: \(place) wraps")
                }
            }
        }
    }
}
