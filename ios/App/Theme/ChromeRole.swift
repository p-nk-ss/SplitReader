import SwiftUI
import UIKit

/// The look of the five tabs (Library, Catalog, Almanac, Words, Settings), said once: what a text is
/// decides its face, size, weight and colour, whichever tab shows it. The sizes are points at the
/// `.large` text size; they scale with Dynamic Type (`ChromeFonts`). Figures that are a screen's own
/// picture (the Almanac's 44 pt numbers, the 64 pt saved word) are no roles. The reader and its sheets
/// have their own look.
enum ChromeRole: CaseIterable, Sendable {
    /// The name of the tab (`chromeTitle`).
    case screenTitle
    /// The one thing a card is about: the book to continue, a saved word's translation.
    case heading
    /// A section's title, a count, a percentage: mono, small.
    case eyebrow
    /// What a row, a card or a setting is called.
    case rowTitle
    /// The line under it: an author, a translation, a setting's value, an excerpt.
    case rowSubtitle
    /// How something works, or what to do next.
    case hint
    /// The one sentence of a screen or a shelf with nothing to show.
    case emptyTitle
    case errorText
    /// A language's code, an unselected pill.
    case badge
    /// A selected pill, a badge or a mark on a filled ground.
    case selectedBadge
    /// The label of a filled button (`prominentButton`).
    case button
    /// The label of every other button (`quietButton`).
    case quietButton
    /// A button that deletes.
    case destructiveButton

    /// The grounds of the tabs.
    enum Ground: CaseIterable, Sendable {
        case screen, card, selectedRow, chip, accent, finished

        func color(_ palette: ReaderPalette) -> UIColor {
            switch self {
            case .screen: palette.bg
            case .card: palette.bg2
            case .selectedRow: palette.accentSoft
            case .chip: palette.bg3
            case .accent: palette.accent
            case .finished: palette.moss
            }
        }
    }

    /// Where a text of this role may stand: it reads at least 4.5:1 there in every palette (`ChromeRoleTests`).
    /// `ink3` is too weak on `bg3` (Sepia 4.1:1) and `accent` is no text colour (Paper 3.9:1).
    var grounds: [Ground] {
        switch self {
        case .rowTitle, .rowSubtitle: [.screen, .card, .selectedRow]
        case .screenTitle: [.screen]
        case .heading, .eyebrow, .hint, .emptyTitle, .errorText: [.screen, .card]
        case .badge: [.chip]
        case .selectedBadge: [.accent, .finished]
        case .button: [.accent]
        case .quietButton, .destructiveButton: [.screen, .card, .chip]
        }
    }

    func color(_ palette: ReaderPalette) -> UIColor {
        switch self {
        case .screenTitle, .heading, .rowTitle, .emptyTitle, .errorText, .quietButton: palette.ink
        case .rowSubtitle, .badge: palette.ink2
        case .eyebrow, .hint: palette.ink3
        case .selectedBadge, .button: palette.onAccent
        case .destructiveButton: palette.danger
        }
    }

    var isMono: Bool { [.eyebrow, .badge, .selectedBadge].contains(self) }

    /// Between the lines: Newsreader's own stand close (Android sets 14 pt text on 20).
    var lineSpacing: CGFloat { isMono ? 0 : 2 }

    /// The role's italic; a view may ask for the other (a saved word is a title in italics).
    var isItalic: Bool { self == .hint || self == .errorText }

    func uiFont(_ dynamicType: DynamicTypeSize, italic: Bool? = nil) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
        func serif(_ size: CGFloat, _ weight: ChromeFonts.Weight) -> UIFont {
            ChromeFonts.serifUIFont(size, weight: weight, italic: italic ?? isItalic, traits: traits)
        }
        return switch self {
        case .eyebrow: ChromeFonts.monoUIFont(11, weight: .regular, traits: traits)
        case .badge, .selectedBadge: ChromeFonts.monoUIFont(11, weight: .medium, traits: traits)
        case .screenTitle:
            // The system's large title grows less than body text; so does this one.
            ChromeFonts.serifUIFont(
                34, weight: .semibold, italic: italic ?? false, traits: traits, metrics: UIFontMetrics(forTextStyle: .largeTitle))
        case .heading: serif(20, .medium)
        case .rowTitle: serif(16, .medium)
        case .emptyTitle: serif(17, .medium)
        case .rowSubtitle, .hint: serif(14, .regular)
        case .errorText: serif(15, .regular)
        case .button, .quietButton, .destructiveButton: serif(15, .medium)
        }
    }
}

extension View {
    /// Draws the text in its role's face and colour.
    func chrome(_ role: ChromeRole, _ palette: ReaderPalette, italic: Bool? = nil) -> some View {
        modifier(ChromeRoleModifier(role: role, palette: palette, italic: italic))
    }

    /// A tab's (or its sheet's) page: the palette's background under everything, a list's own grey taken away.
    func chromeScreen(_ palette: ReaderPalette) -> some View {
        scrollContentBackground(.hidden)
            .background(Color(palette.bg).ignoresSafeArea())
            .environment(\.chromeSeparator, palette.edge)
    }

    /// The one card: `bg2` with a 1 pt `edge` border.
    func chromeCard(_ palette: ReaderPalette) -> some View {
        background(Color(palette.bg2), in: ChromeCard.shape)
            .overlay(ChromeCard.shape.strokeBorder(Color(palette.edge), lineWidth: 1))
    }

    /// A list's or a form's row: the card's ground, `accentSoft` while selected, `edge` between rows.
    func chromeRow(_ palette: ReaderPalette, selected: Bool = false) -> some View {
        listRowBackground(Color((selected ? ChromeRole.Ground.selectedRow : .card).color(palette)))
            .listRowSeparatorTint(Color(ChromeSeparator.color))
    }
}

/// The line between a list's rows. A list keeps the tint a row was first given, so a plain colour stayed
/// the old palette's after a change (light lines on Night). This one is asked again whenever the
/// palette's `edge`, handed down as a trait, changes.
enum ChromeSeparator: UITraitDefinition {
    static let defaultValue = UIColor.separator
    static let affectsColorAppearance = true

    static let color = UIColor { $0[ChromeSeparator.self] }
}

private struct ChromeSeparatorKey: UITraitBridgedEnvironmentKey {
    static let defaultValue = ChromeSeparator.defaultValue
    static func read(from traits: UITraitCollection) -> UIColor { traits[ChromeSeparator.self] }
    static func write(to traits: inout UIMutableTraits, value: UIColor) { traits[ChromeSeparator.self] = value }
}

extension EnvironmentValues {
    fileprivate(set) var chromeSeparator: UIColor {
        get { self[ChromeSeparatorKey.self] }
        set { self[ChromeSeparatorKey.self] = newValue }
    }
}

enum ChromeCard {
    static let radius: CGFloat = 14
    static let shape = RoundedRectangle(cornerRadius: radius)
}

private struct ChromeRoleModifier: ViewModifier {
    let role: ChromeRole
    let palette: ReaderPalette
    let italic: Bool?
    @Environment(\.dynamicTypeSize) private var dynamicType

    func body(content: Content) -> some View {
        content
            .font(Font(role.uiFont(dynamicType, italic: italic)))
            .lineSpacing(role.lineSpacing)
            .foregroundStyle(Color(role.color(palette)))
    }
}

/// A section's title above a list's or a form's rows, in capitals; VoiceOver reads it as written.
struct ChromeSectionHeader: View {
    let title: String
    let palette: ReaderPalette

    var body: some View {
        Text(title.uppercased())
            .tracking(0.5)
            .chrome(.eyebrow, palette)
            .accessibilityLabel(title)
    }
}

/// Nothing to show: the symbol, one sentence, what to do about it, and the button that does it.
struct ChromeEmptyState<Actions: View>: View {
    let title: String
    var symbol: String?
    var hint: String?
    var titleID: String?
    var hintID: String?
    let palette: ReaderPalette
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 40))
                    .foregroundStyle(Color(palette.ink4))
                    .accessibilityHidden(true)
                    .padding(.bottom, 4)
            }
            Text(title)
                .chrome(.emptyTitle, palette)
                .chromeIdentifier(titleID)
            if let hint {
                Text(hint)
                    .chrome(.hint, palette)
                    .chromeIdentifier(hintID)
            }
            actions.padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }
}

extension ChromeEmptyState where Actions == EmptyView {
    init(
        title: String, symbol: String? = nil, hint: String? = nil, titleID: String? = nil, hintID: String? = nil,
        palette: ReaderPalette
    ) {
        self.init(
            title: title, symbol: symbol, hint: hint, titleID: titleID, hintID: hintID, palette: palette,
            actions: { EmptyView() })
    }
}

extension View {
    @ViewBuilder
    func chromeIdentifier(_ id: String?) -> some View {
        if let id { accessibilityIdentifier(id) } else { self }
    }
}

/// A language's code or a pill's label on its ground: `bg3`, or the accent when selected.
struct ChromeBadge: View {
    enum Shape { case tag, pill }

    let text: String
    var selected = false
    var shape = Shape.tag
    let palette: ReaderPalette

    var body: some View {
        Text(verbatim: text)
            .chrome(selected ? .selectedBadge : .badge, palette)
            .padding(.horizontal, shape == .pill ? 10 : 6)
            .padding(.vertical, shape == .pill ? 4 : 2)
            .background(
                Color((selected ? ChromeRole.Ground.accent : .chip).color(palette)),
                in: RoundedRectangle(cornerRadius: shape == .pill ? 100 : 4))
    }
}
