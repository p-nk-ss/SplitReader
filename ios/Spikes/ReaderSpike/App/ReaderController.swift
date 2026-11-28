import SwiftUI
import UIKit

/// Hosts one side-by-side pane (regular width) or two stacked panes (compact width): the top pane is
/// the original and owns the position; the bottom (translation) pane follows it.
final class ReaderController: UIViewController {
    private let model: SpikeModel
    private var panes: [Pane] = []
    private var compact: Bool?
    private var started = false

    init(model: SpikeModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var primary: Pane? { panes.first }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        model.translations.onArrive.append { [weak self] _ in self?.updateSettled() }
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: ReaderController, _) in
            self.rebuildIfNeeded()
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
        FrameMetrics.shared.start(model: model)
        Pane.restAnchorEnabled = !ProcessInfo.processInfo.arguments.contains("-noRestAnchor")
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let holding = self.primary?.isHolding ?? false
                if self.model.holding != holding { self.model.holding = holding }
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        rebuildIfNeeded()
        layoutPanes()
        if !started, view.bounds.height > 0 {
            started = true
            if let p = model.startPosition { primary?.jump(to: p) }
            updateSettled()
        }
    }

    private func rebuildIfNeeded() {
        let isCompact = traitCollection.horizontalSizeClass == .compact
        guard isCompact != compact else { return }
        let carried = primary?.lastPosition
        compact = isCompact
        panes.forEach { $0.collectionView.removeFromSuperview() }
        panes = isCompact
            ? [Pane(role: .original, book: model.book, translations: model.translations),
               Pane(role: .translation, book: model.book, translations: model.translations)]
            : [Pane(role: .sideBySide, book: model.book, translations: model.translations)]
        for pane in panes {
            view.addSubview(pane.collectionView)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            pane.collectionView.addGestureRecognizer(tap)
            pane.onLayout = { [weak self] in self?.updateSettled() }
            pane.onScrollEnd = { [weak self] in self?.save() }
        }
        panes.last?.collectionView.isScrollEnabled = !isCompact   // stacked: the bottom pane follows
        primary?.onPosition = { [weak self] p in self?.positionChanged(p) }
        if isCompact {
            panes.last?.onPosition2 = { [weak self] p in
                guard let self, self.model.position2 != p.label else { return }
                self.model.position2 = p.label
            }
        } else {
            model.position2 = "-"
        }
        FrameMetrics.shared.flingTarget = primary?.collectionView
        layoutPanes()
        if let carried { primary?.jump(to: carried) }
    }

    private func layoutPanes() {
        let b = view.bounds
        if panes.count == 2 {
            let h = (b.height / 2).rounded()
            panes[0].collectionView.frame = CGRect(x: 0, y: 0, width: b.width, height: h - 0.5)
            panes[1].collectionView.frame = CGRect(x: 0, y: h + 0.5, width: b.width, height: b.height - h - 0.5)
        } else {
            panes.first?.collectionView.frame = b
        }
    }

    private func positionChanged(_ p: Position) {
        if model.position != p.label { model.position = p.label }
        if panes.count == 2 { panes[1].follow(p) }
        FrameMetrics.shared.topParagraph = model.book.global(chapter: p.chapter, paragraph: p.paragraph)
        if primary?.isHolding == true { SavedPosition.save(p) }
    }

    private func save() {
        if let p = primary?.currentPosition() { SavedPosition.save(p) }
    }

    private func updateSettled() {
        let pending = panes.filter { $0.role != .original }
            .flatMap { $0.visibleParagraphs() }
            .contains { model.translations.isPending($0) }
        let settled = started && !pending
        if model.settled != settled { model.settled = settled }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let cv = g.view as? UICollectionView else { return }
        let point = g.location(in: cv)
        if let ip = cv.indexPathForItem(at: point), let cell = cv.cellForItem(at: ip) as? ParagraphCell {
            for text in [cell.left, cell.right] where !text.isHidden {
                let local = text.convert(point, from: cv)
                if text.bounds.contains(local), let word = text.word(at: local) {
                    model.word = word
                    return
                }
            }
        }
        model.barsShown.toggle()
    }
}

struct ReaderRepresentable: UIViewControllerRepresentable {
    let model: SpikeModel
    func makeUIViewController(context: Context) -> ReaderController { ReaderController(model: model) }
    func updateUIViewController(_ vc: ReaderController, context: Context) {}
}
