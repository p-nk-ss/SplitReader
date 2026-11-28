import Foundation

/// Seeded generator (SplitMix64): the same book on every launch and every device.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
    mutating func double(_ range: ClosedRange<Double>) -> Double {
        range.lowerBound + Double(next() >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
    }
}

enum Words {
    static let plain = [
        "river", "window", "garden", "morning", "quiet", "carry", "yellow", "paper", "table",
        "walking", "distant", "simple", "bread", "chair", "light", "evening", "small", "green",
        "door", "street", "water", "stone", "letter", "basket", "warm", "slowly", "open", "kitchen",
        "bridge", "cloud", "field", "orange", "pencil", "summer", "winter", "road", "music", "corner",
        "bright", "gentle", "clock", "market", "apple", "shadow", "travel", "button", "candle",
        "forest", "harbor", "pillow", "season", "village", "wooden", "blue", "under", "near",
        "across", "today", "often", "little",
    ]
    static let long = [
        "understanding", "international", "extraordinary", "responsibility", "characteristically",
    ]

    /// One sentence of 6–18 words, capitalised, ending with a full stop.
    static func sentence(_ r: inout SeededRandom) -> String {
        let count = r.int(6...18)
        var words: [String] = []
        for _ in 0..<count {
            words.append(r.int(0...9) == 0 ? long[r.int(0...long.count - 1)] : plain[r.int(0...plain.count - 1)])
        }
        return words.joined(separator: " ").prefix(1).uppercased() + words.joined(separator: " ").dropFirst() + "."
    }
}

struct Position: Equatable, Codable {
    var chapter: Int
    var paragraph: Int
    var offset: Double

    var label: String { "\(chapter):\(paragraph):\(Int(offset.rounded()))" }

    init(chapter: Int, paragraph: Int, offset: Double) {
        self.chapter = chapter; self.paragraph = paragraph; self.offset = offset
    }

    init?(_ text: String) {
        let parts = text.split(separator: ":")
        guard parts.count == 3, let c = Int(parts[0]), let p = Int(parts[1]), let o = Double(parts[2]) else { return nil }
        self.init(chapter: c, paragraph: p, offset: o)
    }
}

enum Row: Hashable {
    case masthead(chapter: Int)
    /// `global` = index into `Book.paragraphs`.
    case paragraph(global: Int)
    case picture(afterGlobal: Int)
}

struct Paragraph {
    let chapter: Int
    let index: Int
    let text: String
    let translation: String
    /// Seconds after the row first appears.
    let delay: Double
}

/// 5,000 paragraphs in 40 chapters, every chapter opens with a masthead, every 97th paragraph is
/// followed by a picture.
final class Book {
    static let chapters = 40
    static let perChapter = 125
    static let pictureSize = CGSize(width: 480, height: 300)

    let paragraphs: [Paragraph]
    let rows: [Row]
    /// global paragraph index → row index
    let rowOfParagraph: [Int]
    let firstRowOfChapter: [Int]

    init() {
        var r = SeededRandom(seed: 20261128)
        var paragraphs: [Paragraph] = []
        var rows: [Row] = []
        var rowOf: [Int] = []
        var chapterRows: [Int] = []
        for c in 0..<Book.chapters {
            chapterRows.append(rows.count)
            rows.append(.masthead(chapter: c))
            for p in 0..<Book.perChapter {
                let sentences = r.int(1...12)
                let text = (0..<sentences).map { _ in Words.sentence(&r) }.joined(separator: " ")
                let factor = r.double(0.6...1.8)
                var translation = ""
                while Double(translation.count) < Double(text.count) * factor {
                    translation += (translation.isEmpty ? "" : " ") + Words.sentence(&r)
                }
                let delay = r.double(0.2...8)
                let global = paragraphs.count
                paragraphs.append(Paragraph(chapter: c, index: p, text: text, translation: translation, delay: delay))
                rowOf.append(rows.count)
                rows.append(.paragraph(global: global))
                if global % 97 == 96 { rows.append(.picture(afterGlobal: global)) }
            }
        }
        self.paragraphs = paragraphs
        self.rows = rows
        self.rowOfParagraph = rowOf
        self.firstRowOfChapter = chapterRows
    }

    func global(chapter: Int, paragraph: Int) -> Int {
        let c = min(max(chapter, 0), Book.chapters - 1)
        return c * Book.perChapter + min(max(paragraph, 0), Book.perChapter - 1)
    }

    /// The paragraph a row belongs to for position purposes: the row's own paragraph, or the next one
    /// (masthead, picture).
    func paragraphForRow(_ row: Int) -> Int? {
        switch rows[row] {
        case .paragraph(let g): return g
        case .masthead(let c): return c * Book.perChapter
        case .picture(let g): return g + 1 < paragraphs.count ? g + 1 : nil
        }
    }
}
