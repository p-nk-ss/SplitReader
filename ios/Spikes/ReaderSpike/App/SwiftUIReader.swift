import SwiftUI

/// Step 6: the same reader as a pure-SwiftUI list (`ScrollView` + `LazyVStack` + `ScrollPosition`),
/// selected with `-swiftui`. Rows still draw text with TextKit (SwiftUI `Text` cannot justify or
/// hyphenate); only the list technology differs.
struct SwiftUIReader: View {
    let model: SpikeModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var ticker = TranslationTicker()
    @State private var top = PaneTracker()
    @State private var bottom = PaneTracker()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if sizeClass == .compact {
                VStack(spacing: 1) {
                    SwiftPane(role: .original, model: model, ticker: ticker, tracker: top)
                    SwiftPane(role: .translation, model: model, ticker: ticker, tracker: bottom)
                        .scrollDisabled(true)
                }
                .background(Color(uiColor: .separator))
            } else {
                SwiftPane(role: .sideBySide, model: model, ticker: ticker, tracker: top)
            }
        }
        .onAppear {
            model.translations.onArrive.append { [ticker] _ in ticker.version += 1 }
            top.onPosition = { [bottom] p in
                if model.position != p.label { model.position = p.label }
                bottom.follow(p)
            }
            top.onSettled = { settledChanged() }
            bottom.onSettled = { settledChanged() }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let holding = top.isHolding
                if model.holding != holding { model.holding = holding }
            }
        }
        .onChange(of: phase) { _, new in
            if new == .background, let p = top.lastPosition { SavedPosition.save(p) }
        }
    }

    private func settledChanged() {
        let pending = sizeClass == .compact ? bottom.pendingVisible : top.pendingVisible
        let settled = top.started && !pending
        if model.settled != settled { model.settled = settled }
    }
}

/// Per-pane bookkeeping kept out of SwiftUI's observation (frames change every frame).
final class PaneTracker {
    var role: Pane.Role = .sideBySide
    var book: Book?
    var translations: Translations?
    /// row → frame in the scroll view's (viewport) coordinates, for realized rows.
    var frames: [Int: CGRect] = [:]
    /// `scrollTo(y:)` coordinates: contentOffset.y + contentInsets.top (the inset was the 32 pt
    /// the first version kept asking for and never got).
    var contentY: CGFloat = 0
    /// The top content inset (safe area under the status bar): the visible top of the text.
    var insetTop: CGFloat = 0
    var viewport: CGSize = .zero
    var hold: (target: Position, deadline: Date)?
    var lastPosition: Position?
    var started = false
    var pendingVisible = true
    var scrollToRow: ((Int) -> Void)?
    var scrollToY: ((CGFloat) -> Void)?
    var onPosition: ((Position) -> Void)?
    var onSettled: (() -> Void)?

    func jump(to p: Position) {
        hold = (p, Date().addingTimeInterval(Pane.holdSeconds))
        lastPosition = p
        onPosition?(p)
        apply()
    }

    var isHolding: Bool {
        guard let h = hold, h.deadline != .distantFuture else { return false }
        return Date() <= h.deadline
    }

    func follow(_ p: Position) {
        hold = (p, .distantFuture)
        apply()
    }

    /// The re-anchoring step: put the hold's target at the viewport top.
    private func apply() {
        guard let h = hold, let book else { return }
        if Date() > h.deadline { hold = nil; return }
        let row = book.rowOfParagraph[book.global(chapter: h.target.chapter, paragraph: h.target.paragraph)]
        guard let f = frames[row] else { scrollToRow?(row); return }
        let delta = f.minY - insetTop + h.target.offset
        if h.deadline != .distantFuture {
            HoldStats.shared.probe = String(format: " inset=%.1f contentY=%.1f targetMinY=%.1f vp=%.0f", insetTop, contentY, f.minY, viewport.height)
        }
        if abs(delta) > 0.5 {
            if h.deadline != .distantFuture { HoldStats.shared.fix(from: contentY, to: contentY + delta) }
            scrollToY?(contentY + delta)
        }
    }

    func changed() {
        guard let book else { return }
        apply()
        if role != .translation, let p = currentPosition(book) {
            lastPosition = p
            onPosition?(p)
            if hold != nil { SavedPosition.save(p) }
        }
        let visible = frames.filter { $0.value.maxY > insetTop && $0.value.minY < viewport.height }.keys
        pendingVisible = role != .original && visible.contains { row in
            if case .paragraph(let g) = book.rows[row] { return translations?.isPending(g) ?? false }
            return false
        }
        onSettled?()
    }

    private func currentPosition(_ book: Book) -> Position? {
        // Frames of rows LazyVStack keeps off screen go stale (seen: 25:59 reported at -427…+32
        // while 25:60 was at -5), so take the LAST row starting at or above the top line.
        guard let row = frames.filter({ $0.value.minY <= insetTop + 0.01 }).keys.max(),
              let g = book.paragraphForRow(row),
              let f = frames[book.rowOfParagraph[g]] else { return nil }
        let p = book.paragraphs[g]
        return Position(chapter: p.chapter, paragraph: p.index, offset: insetTop - f.minY)
    }
}

struct SwiftPane: View {
    let role: Pane.Role
    let model: SpikeModel
    let ticker: TranslationTicker
    let tracker: PaneTracker
    @State private var scroll = ScrollPosition(idType: Int.self)

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<model.book.rows.count, id: \.self) { i in
                    SwiftUIRow(row: i, role: role, model: model, ticker: ticker)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { f in
                            tracker.frames[i] = f
                            tracker.changed()
                        }
                        .onAppear {
                            if role != .original, case .paragraph(let g) = model.book.rows[i] {
                                model.translations.appeared(g)
                            }
                        }
                        .onDisappear { tracker.frames[i] = nil }
                }
            }
            // .scrollTargetLayout() — with it, ScrollPosition re-pins the top id and undoes scrollTo(y:)
        }
        .accessibilityIdentifier(role == .translation ? "spike.list.translation" : "spike.list")
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGPoint.self) {
            CGPoint(x: $0.contentInsets.top, y: $0.contentOffset.y + $0.contentInsets.top)
        } action: { _, g in
            tracker.insetTop = g.x
            tracker.contentY = g.y
            tracker.changed()
        }
        .onScrollPhaseChange { _, new in
            if new == .interacting { tracker.hold = nil }
            if new == .idle, role != .translation, let p = tracker.lastPosition { SavedPosition.save(p) }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            let resized = tracker.viewport != .zero && tracker.viewport != size
            tracker.viewport = size
            if resized, role != .translation, let p = tracker.lastPosition { tracker.jump(to: p) }
        }
        .onChange(of: ticker.version) { tracker.changed() }
        .onAppear {
            tracker.role = role
            tracker.book = model.book
            tracker.translations = model.translations
            tracker.scrollToRow = { row in scroll.scrollTo(id: row, anchor: .top) }
            tracker.scrollToY = { y in scroll.scrollTo(y: y) }
            if role != .translation {
                tracker.started = true
                if let p = model.startPosition { tracker.jump(to: p) }
            }
        }
    }
}
