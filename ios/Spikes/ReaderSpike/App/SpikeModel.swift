import Foundation
import Observation

/// Launch arguments: `-jump c:p:o`, `-reset`, `-instant`, `-swiftui`, `-measure`.
struct LaunchOptions {
    let jump: Position?
    let reset: Bool
    let instant: Bool
    let swiftUI: Bool
    let measure: Bool
    /// `-lateMin <s>`: no translation arrives sooner than this after its row appears.
    let lateMin: Double
    /// `-lateFor c:p:s`: that paragraph's translation arrives exactly s seconds after its row appears.
    let lateFor: Position?

    static let current: LaunchOptions = {
        let args = ProcessInfo.processInfo.arguments
        var jump: Position?
        if let i = args.firstIndex(of: "-jump"), i + 1 < args.count { jump = Position(args[i + 1]) }
        var lateMin = 0.0
        if let i = args.firstIndex(of: "-lateMin"), i + 1 < args.count { lateMin = Double(args[i + 1]) ?? 0 }
        var lateFor: Position?
        if let i = args.firstIndex(of: "-lateFor"), i + 1 < args.count { lateFor = Position(args[i + 1]) }
        return LaunchOptions(jump: jump, reset: args.contains("-reset"), instant: args.contains("-instant"),
                             swiftUI: args.contains("-swiftui"), measure: args.contains("-measure"), lateMin: lateMin,
                             lateFor: lateFor)
    }()
}

enum SavedPosition {
    private static let key = "spike.savedPosition"
    static func load() -> Position? {
        UserDefaults.standard.string(forKey: key).flatMap(Position.init)
    }
    static func save(_ p: Position) {
        UserDefaults.standard.set("\(p.chapter):\(p.paragraph):\(p.offset)", forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// What the SwiftUI chrome and the hidden test elements show.
@Observable
final class SpikeModel {
    var position = "-"
    /// Stacked layout: the translation (bottom) pane's top position; "-" side by side.
    var position2 = "-"
    var word = ""
    var settled = false
    var barsShown = false
    /// A jump's hold is still re-anchoring.
    var holding = false
    var metrics = ""
    /// The `-lateFor` paragraph's translation: "pending" / "arrived" ("" without `-lateFor`).
    var late = ""

    let book: Book = {
        let t = Date()
        let b = Book()
        FrameMetrics.bookMs = Date().timeIntervalSince(t) * 1000
        return b
    }()
    let translations: Translations
    let options = LaunchOptions.current

    init() {
        if options.reset { SavedPosition.clear() }
        var late: (global: Int, delay: Double)?
        if let l = options.lateFor {
            late = (global: book.global(chapter: l.chapter, paragraph: l.paragraph), delay: l.offset)
        }
        translations = Translations(book: book, instant: options.instant, lateMin: options.lateMin, late: late)
        if let late {
            self.late = "pending"
            translations.onArrive.append { [weak self] g in if g == late.global { self?.late = "arrived" } }
        }
    }

    /// Where to open: the `-jump` target, else the saved position, else the start.
    var startPosition: Position? { options.jump ?? SavedPosition.load() }
}
