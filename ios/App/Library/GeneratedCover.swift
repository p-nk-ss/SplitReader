import SwiftUI

/// The cover drawn for a book with no cover file (`HomeCovers.kt`'s `BookCover` fallback): a
/// background, a motif, the title upper-cased and the author in italics. Palette and motif come
/// from a stable hash of the book's key (FNV-1a), so a book keeps its look across launches --
/// Swift's `hashValue` is seeded per process.
struct GeneratedCover: View {
    let key: String
    let title: String
    let author: String

    var body: some View {
        let spec = CoverSpec(key: key)
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .bottomLeading) {
                spec.background
                // Spine highlight.
                LinearGradient(
                    colors: [spec.ink.opacity(0.28), .clear], startPoint: .leading,
                    endPoint: UnitPoint(x: 0.3, y: 0.5))
                Canvas { context, size in
                    let hair = size.width - 16
                    context.fill(Path(CGRect(x: 8, y: 14, width: hair, height: 1)), with: .color(spec.ink.opacity(0.32)))
                    context.fill(Path(CGRect(x: 8, y: 18, width: hair, height: 1)), with: .color(spec.ink.opacity(0.18)))
                    spec.motif.draw(in: &context, color: spec.ink, width: size.width, top: 26, height: 64)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.uppercased())
                        .font(.system(size: w * 0.115, weight: .semibold, design: .serif))
                        .lineLimit(2)
                    Text(author)
                        .font(.system(size: w * 0.08, design: .serif).italic())
                        .opacity(0.75)
                        .lineLimit(1)
                }
                .foregroundStyle(spec.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

/// A generated cover's colours and motif.
struct CoverSpec: Equatable {
    /// `0xRRGGBB`.
    let backgroundHex: Int
    let inkHex: Int
    let motif: CoverMotif

    var background: Color { Color(hex: backgroundHex) }
    var ink: Color { Color(hex: inkHex) }

    init(background: Int, ink: Int, motif: CoverMotif) {
        backgroundHex = background
        inkHex = ink
        self.motif = motif
    }

    init(key: String) {
        let hash = Int(Self.fnv1a(key) % UInt64(Int32.max))
        self.init(
            background: Self.backgrounds[hash % Self.backgrounds.count],
            ink: Self.inks[hash % Self.inks.count],
            motif: CoverMotif.allCases[hash % CoverMotif.allCases.count])
    }

    /// 64-bit FNV-1a of the key's UTF-8 bytes: the same on every launch and device.
    static func fnv1a(_ text: String) -> UInt64 {
        text.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }

    // `HomeCovers.kt`'s fallback palettes; a pair by the same index reads well together.
    private static let backgrounds = [0x5C3320, 0x3C4663, 0x7B2F1A, 0xC5A763, 0x604163, 0x3C7E76, 0x1E1A12, 0x4A3828]
    private static let inks = [0xF0DBB4, 0xE5DAB8, 0xF4E8BC, 0x3A2C1E, 0xEFDAB6, 0xF1DEB9, 0xC49645, 0xE8D5B5]
}

enum CoverMotif: CaseIterable {
    case leaf, cathedral, stripe, dots, sun, circle, horizon

    /// `HomeCovers.kt`'s `drawMotif`, in points.
    func draw(in context: inout GraphicsContext, color: Color, width w: CGFloat, top: CGFloat, height h: CGFloat) {
        let cx = w / 2
        let stroke = StrokeStyle(lineWidth: 1.5)
        func line(_ a: CGPoint, _ b: CGPoint) -> Path { Path { $0.move(to: a); $0.addLine(to: b) } }
        func circle(_ c: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }

        switch self {
        case .leaf:
            let rx = h * 0.25, ry = h * 0.5
            context.stroke(Path(ellipseIn: CGRect(x: cx - rx, y: top, width: rx * 2, height: ry * 2)), with: .color(color), style: stroke)
            context.stroke(line(CGPoint(x: cx, y: top), CGPoint(x: cx, y: top + ry * 2)), with: .color(color), style: stroke)
        case .cathedral:
            let bw = h * 0.5, bh = h * 0.5, arch = h * 0.3
            let left = cx - bw / 2, rectTop = top + arch * 0.8
            context.stroke(Path(CGRect(x: left, y: rectTop, width: bw, height: bh)), with: .color(color), style: stroke)
            let archPath = Path {
                $0.move(to: CGPoint(x: left, y: rectTop))
                $0.addLine(to: CGPoint(x: left, y: top + arch))
                $0.addQuadCurve(to: CGPoint(x: cx + bw / 2, y: top + arch), control: CGPoint(x: cx, y: top))
                $0.addLine(to: CGPoint(x: cx + bw / 2, y: rectTop))
            }
            context.stroke(archPath, with: .color(color), style: stroke)
            context.stroke(line(CGPoint(x: cx, y: rectTop), CGPoint(x: cx, y: rectTop + bh)), with: .color(color), style: stroke)
        case .stripe:
            let barW = h * 0.07, barH = h * 0.75, gap = h * 0.12
            var x = cx - (4 * barW + 3 * gap) / 2
            for i in 0..<4 {
                context.fill(Path(CGRect(x: x, y: top, width: barW, height: barH)), with: .color(color.opacity(1 - Double(i) * 0.2)))
                x += barW + gap
            }
        case .dots:
            let r = h * 0.07, spacing = h * 0.2
            var x = cx - (5 * r * 2 + 4 * spacing) / 2 + r
            for _ in 0..<5 {
                context.stroke(circle(CGPoint(x: x, y: top + h * 0.3), r), with: .color(color), style: stroke)
                x += r * 2 + spacing
            }
        case .sun:
            let r = h * 0.2, cy = top + h * 0.35
            context.fill(circle(CGPoint(x: cx, y: cy), r), with: .color(color))
            context.stroke(line(CGPoint(x: cx - h * 0.4, y: cy + r + 8), CGPoint(x: cx + h * 0.4, y: cy + r + 8)), with: .color(color), style: stroke)
        case .circle:
            let cy = top + h * 0.4
            context.stroke(circle(CGPoint(x: cx, y: cy), h * 0.35), with: .color(color), style: stroke)
            context.stroke(circle(CGPoint(x: cx, y: cy), h * 0.22), with: .color(color), style: stroke)
        case .horizon:
            let lineY = top + h * 0.5, r = h * 0.12
            context.stroke(line(CGPoint(x: cx - h * 0.4, y: lineY), CGPoint(x: cx + h * 0.4, y: lineY)), with: .color(color), style: stroke)
            context.stroke(circle(CGPoint(x: cx, y: lineY - r * 2 - 4), r), with: .color(color), style: stroke)
        }
    }
}

extension Color {
    /// An opaque colour from `0xRRGGBB`.
    init(hex: Int) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}
