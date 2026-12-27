import MirrolitCore
import Testing
@testable import Mirrolit

/// `ReaderListFlush`, the reader module's handle to its list, over fake lists: the orders SwiftUI may
/// make and dismantle lists in. The real list behind it: `ReaderListRepresentableTests`.
@MainActor
struct ReaderListFlushTests {
    @Test("a flush reaches the attached list within the call; none before a list is attached nor after it is detached")
    func attachedOnly() {
        let flush = ReaderListFlush()
        let list = FakeReaderList()
        flush.flush()
        #expect(list.flushes == 0)
        flush.attach(list)
        flush.flush()
        #expect(list.flushes == 1)
        flush.detach(list)
        flush.flush()
        #expect(list.flushes == 1)
    }

    @Test("a new list attached before the old one goes keeps the handle when the old one is detached")
    func newBeforeOldGoes() {
        let flush = ReaderListFlush()
        let (old, new) = (FakeReaderList(), FakeReaderList())
        flush.attach(old)
        flush.attach(new)
        flush.detach(old)
        flush.flush()
        #expect(new.flushes == 1)
        #expect(old.flushes == 0)
    }

    @Test("the handle does not keep its list alive")
    func holdsWeakly() {
        let flush = ReaderListFlush()
        weak var gone: FakeReaderList?
        do {
            let list = FakeReaderList()
            gone = list
            flush.attach(list)
        }
        #expect(gone == nil)
        flush.flush()  // nothing to reach
    }
}
