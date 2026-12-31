import OSLog
import SwiftUI
import UIKit

/// The look of the five tabs (Library, Catalog, Almanac, Words, Settings), said once: what a text is
/// decides its face, size, weight and colour, whichever tab shows it. The sizes are points at the
/// `.large` text size; they scale with Dynamic Type (`ChromeFonts`). The reader and its sheets have their own look.
///
/// Every text also knows the ground it stands on (`chromeGround`, set by the page, the card, the row and the
/// button), and `ChromeCheck` stops a test at a role on a ground it does not declare: a new pair is first added to
/// `grounds`, where `ChromeRoleTests` measures it.
enum ChromeRole: CaseIterable, Sendable {
    /// The name of the tab (`chromeTitle`).
    case screenTitle
    /// The name of a tab's sheet (`chromeSheetTitle`).
    case sheetTitle
    /// A screen's own picture in letters: the Almanac's numbers, the saved word. The view gives its font.
    case figure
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
    /// What the user types.
    case input
    /// A language's code, an unselected pill, a tile's label.
    case badge
    /// The label of a tile that deletes.
    case destructiveBadge
    /// A selected pill, a badge or a mark on a filled ground.
    case selectedBadge
    /// The label of a filled button (`prominentButton`).
    case button
    /// The label of every other button (`quietButton`).
    case quietButton
    /// A button that deletes.
    case destructiveButton
    /// The label of a button that cannot be pressed now ("Deleting…" is read all the same).
    case inactiveButton
    /// A symbol that says something beside a text; the view gives its size.
    case symbol
    /// The streak's flame.
    case accentSymbol

    /// The grounds of the tabs.
    enum Ground: CaseIterable, Sendable {
        case screen, card, selectedRow, chip, accent, finished
        /// The navigation bar's glass over the page.
        case bar

        func color(_ palette: ReaderPalette) -> UIColor {
            switch self {
            case .screen, .bar: palette.bg
            case .card: palette.bg2
            case .selectedRow: palette.accentSoft
            case .chip: palette.bg3
            case .accent: palette.accent
            case .finished: palette.moss
            }
        }
    }

    /// Where this role may stand: it reads at least `leastContrast` there in every palette (`ChromeRoleTests`).
    /// `ink3` is too weak on `bg3` (Sepia 4.1:1) and `accent` is no text colour (Paper 3.9:1).
    var grounds: [Ground] {
        switch self {
        case .rowTitle, .rowSubtitle: [.screen, .card, .selectedRow]
        case .screenTitle, .sheetTitle: [.bar]
        case .heading, .eyebrow, .hint, .emptyTitle, .errorText, .figure, .inactiveButton: [.screen, .card]
        case .input: [.card]
        case .badge, .destructiveBadge: [.chip]
        case .selectedBadge: [.accent, .finished]
        case .button: [.accent]
        case .quietButton: [.card, .chip, .bar]
        case .destructiveButton: [.card, .chip]
        case .symbol: [.screen, .card, .chip]
        case .accentSymbol: [.selectedRow]
        }
    }

    var isSymbol: Bool { self == .symbol || self == .accentSymbol }

    /// WCAG's least contrast: 4.5:1 for text, 3:1 for a symbol.
    var leastContrast: Double { isSymbol ? 3 : 4.5 }

    /// Why this role may not be drawn on `ground`; nil when it may. No ground means the view stands in no
    /// `chromeScreen`, card or row.
    func problem(on ground: Ground?) -> String? {
        if let ground, grounds.contains(ground) { return nil }
        return "\(self) drawn on \(ground.map { "\($0)" } ?? "no known ground"), which it does not declare"
    }

    func color(_ palette: ReaderPalette) -> UIColor {
        switch self {
        case .screenTitle, .sheetTitle, .figure, .heading, .rowTitle, .emptyTitle, .errorText, .input, .quietButton: palette.ink
        case .rowSubtitle, .badge: palette.ink2
        case .eyebrow, .hint, .inactiveButton, .symbol: palette.ink3
        case .accentSymbol: palette.accent
        case .selectedBadge, .button: palette.onAccent
        case .destructiveButton, .destructiveBadge: palette.danger
        }
    }

    var isMono: Bool { [.eyebrow, .badge, .destructiveBadge, .selectedBadge].contains(self) }

    /// Between the letters.
    var tracking: CGFloat { self == .eyebrow ? 0.5 : 0 }

    /// Between the lines: Newsreader's own stand close (Android sets 14 pt text on 20).
    var lineSpacing: CGFloat { isMono ? 0 : 2 }

    /// The role's italic; a view may ask for the other (a saved word is a title in italics).
    var isItalic: Bool { self == .hint || self == .errorText }

    func uiFont(_ dynamicType: DynamicTypeSize, italic: Bool? = nil) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
        func serif(_ size: CGFloat, _ weight: ChromeFonts.Weight) -> UIFont {
            Self.serifUIFont(size, weight: weight, italic: italic ?? isItalic, dynamicType: dynamicType)
        }
        return switch self {
        case .eyebrow: ChromeFonts.monoUIFont(11, weight: .regular, traits: traits)
        case .badge, .destructiveBadge, .selectedBadge: ChromeFonts.monoUIFont(11, weight: .medium, traits: traits)
        case .screenTitle:
            // The system's large title grows less than body text; so does this one.
            ChromeFonts.serifUIFont(
                34, weight: .semibold, italic: italic ?? false, traits: traits,
                metrics: UIFontMetrics(forTextStyle: .largeTitle), cyrillic: true)
        case .heading: serif(20, .medium)
        case .rowTitle: serif(16, .medium)
        case .emptyTitle, .sheetTitle: serif(17, .medium)
        case .figure: serif(44, .medium)
        case .rowSubtitle, .hint, .input: serif(14, .regular)
        case .errorText: serif(15, .regular)
        case .button, .quietButton, .destructiveButton, .inactiveButton: serif(15, .medium)
        case .symbol, .accentSymbol: UIFont.systemFont(ofSize: 18)
        }
    }

    /// The tabs' Newsreader, with Literata for Cyrillic: the one place the tabs take it from.
    static func serifUIFont(
        _ size: CGFloat, weight: ChromeFonts.Weight, italic: Bool = false, dynamicType: DynamicTypeSize
    ) -> UIFont {
        ChromeFonts.serifUIFont(
            size, weight: weight, italic: italic,
            traits: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType)), cyrillic: true)
    }
}

extension EnvironmentValues {
    /// What the text here stands on.
    @Entry var chromeGround: ChromeRole.Ground?

    /// Another check than the app's, for what a test hosts to listen.
    @Entry var chromeCheck: ChromeCheck?
}

/// What the unit tests' `ChromeIssueRecorder` is to the app.
@objc protocol ChromeProblemRecorder {
    /// Fails the running test with `problem`; false when none is running.
    static func record(_ problem: String) -> Bool
}

/// Told of every role drawn where it may not stand. A unit test that draws it fails and the run goes on; the
/// process stops where no test can be named (a view drawn from the run loop, an app launched by a UI test);
/// any other debug run logs the pair once and goes on, so a build on a device never dies of a colour.
@MainActor
final class ChromeCheck {
    /// Given by the UI tests to the app they launch: it runs in a process of its own and cannot tell.
    static let stopsArgument = "-debugChromeStops"

    static let app = ChromeCheck(
        stops: stops(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment),
        log: { Logger(subsystem: "io.mirrolit.app", category: "chrome").fault("\($0, privacy: .public)") },
        stop: { if !failsTest($0) { assertionFailure($0) } })

    /// The recorder is found by its name: the app links no test framework. False where there is none (a UI
    /// test's app), or no test to fail.
    private static func failsTest(_ problem: String) -> Bool {
        (NSClassFromString("ChromeIssueRecorder") as? any ChromeProblemRecorder.Type)?.record(problem) ?? false
    }

    private let stops: Bool
    private let log: (String) -> Void
    private let stop: (String) -> Void
    private var logged: Set<String> = []

    init(stops: Bool, log: @escaping (String) -> Void, stop: @escaping (String) -> Void) {
        self.stops = stops
        self.log = log
        self.stop = stop
    }

    /// Whether this process is a test's: the unit tests' host (XCTest sets the variable) or an app launched
    /// by a UI test.
    static func stops(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains(stopsArgument) || environment["XCTestConfigurationFilePath"] != nil
    }

    func draws(_ roles: [ChromeRole], on ground: ChromeRole.Ground?) {
        #if DEBUG
        for problem in roles.compactMap({ $0.problem(on: ground) }) {
            // A crash report leaves the message out; the log keeps it.
            if logged.insert(problem).inserted { log(problem) }
            if stops { stop(problem) }
        }
        #endif
    }
}

extension View {
    /// Draws the text in its role's face and colour; `font` instead of the role's for a figure or a symbol,
    /// or where a view shared with the reader keeps its size there; `also` a second role whose colour a part
    /// of the text has.
    func chrome(
        _ role: ChromeRole, _ palette: ReaderPalette, italic: Bool? = nil, font: Font? = nil, also: ChromeRole? = nil
    ) -> some View {
        modifier(ChromeRoleModifier(role: role, palette: palette, italic: italic, font: font, also: also))
    }

    /// A tab's (or its sheet's) page: the palette's background under everything, a list's own grey taken away.
    func chromeScreen(_ palette: ReaderPalette) -> some View {
        scrollContentBackground(.hidden)
            .background(Color(palette.bg).ignoresSafeArea())
            .environment(\.chromeSeparator, palette.edge)
            .environment(\.chromeGround, .screen)
    }

    /// The one card: `bg2` with a 1 pt `edge` border.
    func chromeCard(_ palette: ReaderPalette) -> some View {
        environment(\.chromeGround, .card)
            .background(Color(palette.bg2), in: ChromeCard.shape)
            .overlay(ChromeCard.shape.strokeBorder(Color(palette.edge), lineWidth: 1))
    }

    /// A list's or a form's row: the card's ground, `edge` between rows.
    func chromeRow(_ palette: ReaderPalette) -> some View {
        environment(\.chromeGround, .card)
            .listRowBackground(Color(ChromeRole.Ground.card.color(palette)))
            .listRowSeparatorTint(Color(ChromeSeparator.color))
    }

    /// A row of a list with a selection: `accentSoft` while selected. The ground is the content's own, over
    /// the cell's whole width, and the cell keeps the system's background under it: a cell with a
    /// `listRowBackground` answers a hardware keyboard's focus with a square ring.
    func chromeSelectableRow(_ palette: ReaderPalette, selected: Bool, isLast: Bool) -> some View {
        let ground: ChromeRole.Ground = selected ? .selectedRow : .card
        return padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .environment(\.chromeGround, ground)
            .background(Color(ground.color(palette)))
            .overlay(alignment: .bottom) {
                if !isLast {
                    Rectangle().fill(Color(palette.edge)).frame(height: 1).padding(.horizontal, 16)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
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
    let font: Font?
    let also: ChromeRole?
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.chromeGround) private var ground
    @Environment(\.chromeCheck) private var check

    func body(content: Content) -> some View {
        let _ = (check ?? .app).draws([role, also].compactMap { $0 }, on: ground)
        content
            .font(font ?? Font(role.uiFont(dynamicType, italic: italic)))
            .lineSpacing(font == nil ? role.lineSpacing : 0)
            .tracking(role.tracking)
            .foregroundStyle(Color(role.color(palette)))
    }
}

/// A section's title above a list's or a form's rows, in capitals; VoiceOver reads it as written.
struct ChromeSectionHeader: View {
    let title: String
    let palette: ReaderPalette

    var body: some View {
        Text(title.uppercased())
            .chrome(.eyebrow, palette)
            .environment(\.chromeGround, .screen)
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
                    .foregroundStyle(Color(palette.ink4)) // decorative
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
            .environment(\.chromeGround, selected ? .accent : .chip)
            .background(
                Color((selected ? ChromeRole.Ground.accent : .chip).color(palette)),
                in: RoundedRectangle(cornerRadius: shape == .pill ? 100 : 4))
    }
}
