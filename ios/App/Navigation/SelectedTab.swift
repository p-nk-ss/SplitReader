import Observation

/// The app's tabs, in the order `RootTabs` shows them.
enum AppTab: Hashable, CaseIterable {
    case library
    case catalog
    case almanac
    case words
    case settings
}

/// The one owner of which tab is selected (made by `AppContainer`; `RootTabs` binds to it and holds no
/// selection of its own), and the one rule about readers in tabs: **a reader is pushed, and stays
/// pushed, only in the selected tab.**
///
/// - The Catalog's and the Library's view models ask `isSelected` before they open a book.
/// - `select` closes what the left tab shows before the new tab is selected, all in the caller's turn:
///   first its readers leave (`ReaderViewModel.leave`: the place stored, the session ended, nothing
///   written afterwards), then the tab's `onLeave` actions run (the view model clears `openedBook`, so
///   SwiftUI pops the reader). So the next statement may already read or delete that book's data:
///   SwiftUI delivers the reader's disappearances only some hundreds of milliseconds later (measured on
///   both simulators), when they find a reader that has left.
@MainActor
@Observable
final class SelectedTab {
    private(set) var tab = AppTab.library
    /// How many times the selection has changed: the same number means the tab was not left meanwhile.
    @ObservationIgnored private(set) var changes = 0
    /// The readers opened in each tab that still live. More than one: `ReaderScreen` was given another
    /// book, or a reader closed with Back has not gone yet. Each may still have a place to store.
    @ObservationIgnored private var readers: [AppTab: [WeakReader]] = [:]
    @ObservationIgnored private var leaveActions: [AppTab: [@MainActor () -> Void]] = [:]

    private struct WeakReader {
        weak var reader: ReaderViewModel?
    }

    /// Selects `new` (a tap on a tab, "Open in"). The tab already selected: nothing happens.
    func select(_ new: AppTab) {
        guard new != tab else { return }
        changes += 1
        readers.removeValue(forKey: tab)?.forEach { $0.reader?.leave() }
        leaveActions[tab]?.forEach { $0() }
        tab = new
    }

    func isSelected(_ tab: AppTab) -> Bool { self.tab == tab }

    /// Runs `action` each time `tab` is left, after its reader has left and before the next tab is
    /// selected. Kept for the owner's life, so it holds its target weakly.
    func onLeave(_ tab: AppTab, _ action: @escaping @MainActor () -> Void) {
        leaveActions[tab, default: []].append(action)
    }

    /// `reader` was made for `tab`: it leaves with the tab, at once when the tab has been left meanwhile
    /// (SwiftUI may still build a screen whose destination was just cleared).
    func readerOpened(_ reader: ReaderViewModel, in tab: AppTab) {
        guard isSelected(tab) else {
            reader.leave()
            return
        }
        readers[tab] = readers[tab, default: []].filter { $0.reader != nil } + [WeakReader(reader: reader)]
    }
}
