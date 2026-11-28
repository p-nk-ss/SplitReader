import Foundation

/// Fake translator: a paragraph's translation arrives `delay` seconds after its row first appears
/// (at once with `-instant`).
final class Translations {
    private let book: Book
    private let instant: Bool
    private let lateMin: Double
    private var arrived: Set<Int> = []
    private var requested: Set<Int> = []
    /// Called on the main thread with the global paragraph index.
    var onArrive: [(Int) -> Void] = []

    init(book: Book, instant: Bool, lateMin: Double = 0) {
        self.book = book
        self.instant = instant
        self.lateMin = lateMin
    }

    func text(_ global: Int) -> String? {
        instant || arrived.contains(global) ? book.paragraphs[global].translation : nil
    }

    func isPending(_ global: Int) -> Bool { text(global) == nil }

    /// The row showing this paragraph appeared on screen.
    func appeared(_ global: Int) {
        guard !instant, !requested.contains(global) else { return }
        requested.insert(global)
        let delay = max(book.paragraphs[global].delay, lateMin)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.arrived.insert(global)
            HoldStats.shared.arrived()
            for f in self.onArrive { f(global) }
        }
    }
}
