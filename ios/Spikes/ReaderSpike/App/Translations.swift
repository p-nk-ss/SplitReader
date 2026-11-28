import Foundation

/// Fake translator: a paragraph's translation arrives `delay` seconds after its row first appears
/// (at once with `-instant`).
final class Translations {
    private let book: Book
    private let instant: Bool
    private var arrived: Set<Int> = []
    private var requested: Set<Int> = []
    /// Called on the main thread with the global paragraph index.
    var onArrive: [(Int) -> Void] = []

    init(book: Book, instant: Bool) {
        self.book = book
        self.instant = instant
    }

    func text(_ global: Int) -> String? {
        instant || arrived.contains(global) ? book.paragraphs[global].translation : nil
    }

    func isPending(_ global: Int) -> Bool { text(global) == nil }

    /// The row showing this paragraph appeared on screen.
    func appeared(_ global: Int) {
        guard !instant, !requested.contains(global) else { return }
        requested.insert(global)
        let delay = book.paragraphs[global].delay
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.arrived.insert(global)
            for f in self.onArrive { f(global) }
        }
    }
}
