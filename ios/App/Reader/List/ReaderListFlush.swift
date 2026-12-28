import Foundation

/// A list that can report its place now (`ReaderListController`; a fake in the view model's tests).
@MainActor
protocol ReaderPlaceReporting: AnyObject {
    /// Reports the Reading position on top now, unless it is the one last reported.
    func flushPosition()
}

/// The reader module's way to its list (spec 2026-12-27, D2): one per `ReaderViewModel`, handed to
/// `ReaderList`, which attaches its controller. `flush()` is a plain call on the main actor: when it
/// returns, whoever hears the list's positions has the place on top. With no list — none made yet, or
/// it is gone — it does nothing.
///
/// The list is held weakly and named when it goes: a list remade by SwiftUI may attach before the old
/// one is dismantled, and the old one's `detach` then leaves the new one attached. Two readers alive at
/// once have a handle each.
@MainActor
final class ReaderListFlush {
    private weak var list: (any ReaderPlaceReporting)?

    /// `list` is the one to flush from now on.
    func attach(_ list: any ReaderPlaceReporting) {
        self.list = list
    }

    /// `list` is going; nothing if another one has been attached since.
    func detach(_ list: any ReaderPlaceReporting) {
        if self.list === list { self.list = nil }
    }

    func flush() {
        list?.flushPosition()
    }
}
