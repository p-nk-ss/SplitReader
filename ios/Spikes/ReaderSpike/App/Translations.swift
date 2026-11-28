import Foundation

/// Fake translator: a paragraph's translation arrives `delay` seconds after its row first appears
/// (at once with `-instant`). `-lateFor c:p:s` makes one named paragraph arrive exactly `s` seconds
/// after its row first appears, even with `-instant`.
final class Translations {
    private let book: Book
    private let instant: Bool
    private let lateMin: Double
    /// The `-lateFor` paragraph (global index) and its fixed delay.
    let late: (global: Int, delay: Double)?
    private var arrived: Set<Int> = []
    private var requested: Set<Int> = []
    /// Called on the main thread with the global paragraph index.
    var onArrive: [(Int) -> Void] = []

    init(book: Book, instant: Bool, lateMin: Double = 0, late: (global: Int, delay: Double)? = nil) {
        self.book = book
        self.instant = instant
        self.lateMin = lateMin
        self.late = late
    }

    private func isInstant(_ global: Int) -> Bool { instant && global != late?.global }

    func text(_ global: Int) -> String? {
        isInstant(global) || arrived.contains(global) ? book.paragraphs[global].translation : nil
    }

    func isPending(_ global: Int) -> Bool { text(global) == nil }

    /// The row showing this paragraph appeared on screen.
    func appeared(_ global: Int) {
        guard !isInstant(global), !requested.contains(global) else { return }
        requested.insert(global)
        let delay = global == late?.global ? late!.delay : max(book.paragraphs[global].delay, lateMin)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.arrived.insert(global)
            for f in self.onArrive { f(global) }
        }
    }
}
