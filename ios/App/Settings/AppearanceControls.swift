import MirrolitCore
import SwiftUI

/// The reading-appearance controls shared by Settings' "Reading" section and (next) the reader's
/// Display sheet: a port of `ThemeSwatchRow` + `TypographyControls` + the Settings margin slider and
/// illustrations toggle (`SettingsControls.kt`, `ThemeSwatchRow.kt`, `SettingsScreen.kt:156-211`),
/// plus the iOS-only hyphenation toggle. Each control hands `onChange` a transform of the current
/// appearance; bounds are applied only by `ReadingAppearance.sanitized()` where it is stored.
/// Swatches and typeface chips are drawn here; sliders and switches are the system's, tinted with
/// the palette's accent.
struct AppearanceControls: View {
    let appearance: ReadingAppearance
    /// Settings shows "Page margins"; the reader's Display sheet does not (Android: Settings only).
    let showsMargins: Bool
    let onChange: (@Sendable (ReadingAppearance) -> ReadingAppearance) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    private var palette: ReaderPalette { ReaderPalette.of(appearance.theme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrow("Theme")
            Spacer().frame(height: 8)
            themeSwatches
            Spacer().frame(height: 16)
            eyebrow("Typeface")
            Spacer().frame(height: 8)
            fontChips
            Spacer().frame(height: 16)
            VStack(spacing: 12) {
                slider("Font size", \.textSize, Self.wholeLabel(appearance.textSize, unit: "sp"),
                       ReadingDefaults.TEXT_SIZE_RANGE, id: "font_size_slider")
                slider("Line height", \.lineHeight, Self.lineHeightLabel(appearance.lineHeight),
                       ReadingDefaults.LINE_HEIGHT_RANGE, id: "line_height_slider")
                slider("Paragraph spacing", \.paragraphSpacing, Self.wholeLabel(appearance.paragraphSpacing, unit: "dp"),
                       ReadingDefaults.PARAGRAPH_SPACING_RANGE, id: "paragraph_spacing_slider")
                slider("Letter spacing", \.letterSpacing, Self.letterSpacingLabel(appearance.letterSpacing),
                       ReadingDefaults.LETTER_SPACING_RANGE, id: "letter_spacing_slider")
                slider("First-line indent", \.textIndent, Self.wholeLabel(appearance.textIndent, unit: "sp"),
                       ReadingDefaults.TEXT_INDENT_RANGE, id: "first_line_indent_slider")
                toggle("Justify text", "Align both edges of each line", \.justify, id: "justify_switch")
                toggle("Hyphenation", "Break long words at line ends", \.hyphenate, id: "hyphenation_switch")
                if showsMargins {
                    slider("Page margins", \.horizontalMargin, Self.wholeLabel(appearance.horizontalMargin, unit: "dp"),
                           ReadingDefaults.HORIZONTAL_MARGIN_RANGE, id: "page_margins_slider")
                }
                toggle("Show illustrations", "Display book images inline", \.showIllustrations, id: "show_illustrations_switch")
            }
        }
        .tint(Color(palette.accent))
    }

    // MARK: Labels (Android's unit strings; the decimals always with a dot)

    /// `"${value.toInt()}<unit>"`: truncated, no space (`16sp`, `18dp`). A non-finite value reads 0.
    nonisolated static func wholeLabel(_ value: Float, unit: String) -> String {
        "\(value.isFinite ? Int(value) : 0)\(unit)"
    }

    /// `×1.50`. Fixed POSIX locale: Android formats with the device locale (`×1,50` in Russian).
    nonisolated static func lineHeightLabel(_ value: Float) -> String {
        "×" + String(format: "%.2f", locale: posix, Double(value))
    }

    /// `0.00sp`, POSIX locale as `lineHeightLabel`.
    nonisolated static func letterSpacingLabel(_ value: Float) -> String {
        String(format: "%.2f", locale: posix, Double(value)) + "sp"
    }

    nonisolated private static let posix = Locale(identifier: "en_US_POSIX")

    /// The transform a control hands `onChange`: `field` set to `value`. Setting (not flipping)
    /// keeps a value delivered twice before the appearance comes back the same.
    nonisolated static func set<V: Sendable>(
        _ field: WritableKeyPath<ReadingAppearance, V> & Sendable, _ value: V
    ) -> @Sendable (ReadingAppearance) -> ReadingAppearance {
        { var a = $0; a[keyPath: field] = value; return a }
    }

    /// `ReadingFont.entries.chunked(3)`.
    nonisolated static let fontRows: [[ReadingFont]] = stride(from: 0, to: ReadingFont.allCases.count, by: 3).map {
        Array(ReadingFont.allCases[$0..<min($0 + 3, ReadingFont.allCases.count)])
    }

    // MARK: Pieces

    /// `SectionEyebrow`: uppercased JetBrains Mono 11, tracking 0.5, ink3.
    private func eyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            .tracking(0.5)
            .foregroundStyle(Color(palette.ink3))
            .accessibilityAddTraits(.isHeader)
    }

    /// `ThemeSwatchRow`: four equal boxes, each drawn in its own palette.
    private var themeSwatches: some View {
        HStack(spacing: 10) {
            ForEach(ReaderThemeKey.allCases, id: \.self) { key in
                let p = ReaderPalette.of(key)
                let selected = appearance.theme == key
                Button { onChange { var a = $0; a.theme = key; return a } } label: {
                    VStack(spacing: 0) {
                        Text("Aa")
                            .font(ChromeFonts.serif(16, weight: .medium, dynamicType: dynamicType))
                            .foregroundStyle(Color(p.ink))
                        Text(p.displayName.uppercased())
                            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                            .foregroundStyle(Color(p.ink2))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color(p.bg), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color(selected ? p.ink : p.edge), lineWidth: selected ? 2 : 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.displayName)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("theme_\(key.rawValue)")
            }
        }
    }

    /// `TypographyControls`' typeface grid: rows of three chips, each label in its own font.
    private var fontChips: some View {
        VStack(spacing: 8) {
            ForEach(Self.fontRows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { font in fontChip(font) }
                    ForEach(0..<(3 - row.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
    }

    /// `FontChip`: the selected one inverted (ink background, bg text).
    private func fontChip(_ font: ReadingFont) -> some View {
        let selected = appearance.font == font
        return Button { onChange { var a = $0; a.font = font; return a } } label: {
            Text(font.displayName)
                .font(Font(font.uiFont(size: 13, weight: 500)))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(Color(selected ? palette.bg : palette.ink))
                // One height for every chip: the faces' own line heights differ by a few points.
                .frame(maxWidth: .infinity, minHeight: 20)
                .padding(.vertical, 12)
                .padding(.horizontal, 6)
                .background(Color(selected ? palette.ink : palette.bg2), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color(selected ? palette.ink : palette.edge), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("font_\(font.rawValue)")
    }

    /// `SliderRow`: label and value over a continuous slider (no steps; stored unrounded).
    private func slider(
        _ label: String, _ field: WritableKeyPath<ReadingAppearance, Float> & Sendable, _ value: String,
        _ range: ClosedRange<Float>, id: String
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(label)
                    .font(ChromeFonts.serif(14, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink))
                Spacer()
                Text(value)
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .tracking(0.3)
                    .foregroundStyle(Color(palette.ink3))
            }
            Slider(
                value: Binding(
                    get: { appearance[keyPath: field] },
                    set: { v in onChange(Self.set(field, v)) }),
                in: range
            ) {
                Text(label)
            }
            .accessibilityValue(value)
            .accessibilityIdentifier(id)
        }
    }

    /// `ToggleRow`: label over an italic sub-line, the system switch at the end.
    private func toggle(
        _ label: String, _ sub: String, _ field: WritableKeyPath<ReadingAppearance, Bool> & Sendable, id: String
    ) -> some View {
        Toggle(isOn: Binding(
            get: { appearance[keyPath: field] },
            set: { v in onChange(Self.set(field, v)) })
        ) {
            VStack(alignment: .leading, spacing: 0) {
                Text(label)
                    .font(ChromeFonts.serif(14, weight: .medium, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink))
                Text(sub)
                    .font(ChromeFonts.serif(12, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink3))
            }
        }
        .accessibilityIdentifier(id)
    }
}
