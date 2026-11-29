import Foundation
import Testing
@testable import MirrolitCore

/// An InputStream that hands out at most one byte per read, to expose short reads.
private final class DripStream: InputStream {
    private let bytes: [UInt8]
    private var position = 0
    private var status: Stream.Status = .notOpen

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        super.init(data: Data())
    }

    override func open() { status = .open }
    override func close() { status = .closed }
    override var streamStatus: Stream.Status { status }
    override var streamError: Error? { nil }
    override var hasBytesAvailable: Bool { position < bytes.count }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        if len == 0 || position >= bytes.count { return 0 }
        buffer[0] = bytes[position] // never fills more than 1 byte
        position += 1
        return 1
    }

    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, length len: UnsafeMutablePointer<Int>) -> Bool { false }
}

/// An effectively infinite stream of zero bytes that counts how many it served: proves a bounded
/// read stops shortly after the budget instead of draining a huge / zip-bomb stream.
private final class CountingInfiniteStream: InputStream {
    private(set) var bytesServed: Int64 = 0
    private var status: Stream.Status = .notOpen

    init() { super.init(data: Data()) }

    override func open() { status = .open }
    override func close() { status = .closed }
    override var streamStatus: Stream.Status { status }
    override var streamError: Error? { nil }
    override var hasBytesAvailable: Bool { true }

    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        buffer.update(repeating: 0, count: len)
        bytesServed += Int64(len)
        return len
    }

    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, length len: UnsafeMutablePointer<Int>) -> Bool { false }
}

/// A stream whose every read fails.
private final class FailingStream: InputStream {
    struct Broken: Error {}
    init() { super.init(data: Data()) }
    override func open() {}
    override var streamStatus: Stream.Status { .error }
    override var streamError: Error? { Broken() }
    override var hasBytesAvailable: Bool { true }
    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int { -1 }
}

private func opened<S: InputStream>(_ stream: S) -> S {
    stream.open()
    return stream
}

@Suite struct StreamReadingTests {
    @Test("readUpTo_fillsDespiteShortReads") func readUpToFillsDespiteShortReads() throws {
        let data = (0..<256).map { UInt8($0) }
        #expect(try readUpTo(opened(DripStream(data)), 256) == Data(data))
    }

    @Test("readUpTo_truncatesAtEof") func readUpToTruncatesAtEof() throws {
        let data = (0..<10).map { UInt8($0) }
        let got = try readUpTo(opened(DripStream(data)), 256)
        #expect(got.count == 10)
        #expect(got == Data(data))
    }

    @Test("readAllBounded_returnsBytesWithinLimit") func readAllBoundedReturnsBytesWithinLimit() throws {
        let data = Data((0..<1000).map { UInt8($0 % 256) })
        #expect(try readAllBounded(opened(InputStream(data: data)), maxBytes: 2000) == data)
    }

    @Test("readAllBounded_throwsWhenExceeded") func readAllBoundedThrowsWhenExceeded() {
        #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
            try readAllBounded(opened(InputStream(data: Data(count: 5000))), maxBytes: 1024)
        }
    }

    @Test("readAllBounded_stopsShortlyAfterBudget_neverDrainsTheRest")
    func readAllBoundedStopsShortlyAfterBudget() {
        let stream = opened(CountingInfiniteStream())
        let maxBytes: Int64 = 10_000
        #expect(throws: BookTooLargeException.self) {
            try readAllBounded(stream, maxBytes: maxBytes)
        }
        #expect(stream.bytesServed <= maxBytes + 8 * 1024)
    }

    /// Not in the Kotlin test (Java throws IOException from read): a Swift stream reports a failed
    /// read with -1, which must surface as an error, not as a short, "complete" read.
    @Test func aFailedReadThrows() {
        #expect(throws: FailingStream.Broken.self) { try readUpTo(FailingStream(), 16) }
        #expect(throws: FailingStream.Broken.self) { try readAllBounded(FailingStream(), maxBytes: 16) }
    }

    @Test func tooLargeIsALocalizedError() {
        let error = BookTooLargeException(message: "Book is too large to open safely.")
        #expect(error.errorDescription == "Book is too large to open safely.")
    }
}
